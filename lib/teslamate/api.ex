defmodule TeslaMate.Api do
  use GenServer

  require Logger

  alias TeslaMate.Auth.Tokens
  alias TeslaMate.{Vehicles, Convert}
  alias TeslaApi.Auth
  alias TeslaApi.Vehicle.State.{Charge, Climate, Drive, VehicleConfig, VehicleState}

  import Core.Dependency, only: [call: 3, call: 2]

  defmodule State do
    defstruct name: nil, deps: %{}, refresh_timer: nil
  end

  @timeout :timer.minutes(2)
  @name __MODULE__

  # API

  def start_link(opts) do
    opts = Keyword.put_new(opts, :name, @name)
    name = Keyword.fetch!(opts, :name)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  # Pending login calls can contain credentials or a provider callback.
  @impl true
  def format_status(status) do
    redacted = %{message: "[REDACTED]", log: [], reason: :redacted}
    Map.merge(status, Map.take(redacted, Map.keys(status)))
  end

  ## State

  def list_vehicles(name \\ @name) do
    with {:ok, auth} <- fetch_auth(name) do
      TeslaApi.Vehicle.list(auth)
      |> handle_result(name)
    end
  end

  def get_vehicle(name \\ @name, id) do
    if name == @name and TeslaMate.TeslaFleet.fleet_collector?(id) do
      TeslaMate.TeslaFleet.collector_vehicle(id, false)
    else
      with {:ok, auth} <- fetch_auth(name) do
        TeslaApi.Vehicle.get(auth, id)
        |> handle_result(name)
      end
    end
    |> status_response()
  end

  # A proxy may append cached detail fields to the status endpoint. These
  # are not proof of activity, and must not bypass the collector's probe.
  defp status_response({:ok, %TeslaApi.Vehicle{} = vehicle}) do
    {:ok,
     %{
       vehicle
       | drive_state: nil,
         charge_state: nil,
         climate_state: nil,
         vehicle_state: nil,
         vehicle_config: nil,
         gui_settings: nil
     }}
  end

  defp status_response(result), do: result

  def get_vehicle_with_state(name \\ @name, id) do
    if name == @name and TeslaMate.TeslaFleet.fleet_collector?(id) do
      TeslaMate.TeslaFleet.collector_vehicle(id, true)
    else
      with {:ok, auth} <- fetch_auth(name) do
        TeslaApi.Vehicle.get_with_state(auth, id)
        |> handle_result(name)
      end
    end
    |> detail_response()
  end

  # Only validate live detail responses. Imports have their own older schema,
  # and the light endpoint intentionally has no drive_state. An incomplete
  # snapshot cannot be stored or used as another online confirmation.
  def validate_snapshot(result), do: detail_response(result)

  defp detail_response({:ok, %TeslaApi.Vehicle{state: "online"} = car} = result) do
    with %Drive{latitude: lat, longitude: lng, timestamp: ts} <- car.drive_state,
         true <- is_number(lat) and lat >= -90 and lat <= 90,
         true <- is_number(lng) and lng >= -180 and lng <= 180,
         %Charge{timestamp: charge_ts} <- car.charge_state,
         %VehicleState{timestamp: state_ts} <- car.vehicle_state,
         %VehicleConfig{} <- car.vehicle_config,
         %Climate{} <- car.climate_state,
         true <- Enum.all?([ts, charge_ts, state_ts], &valid_timestamp?/1) do
      result
    else
      _ -> {:error, :incomplete_vehicle_data}
    end
  end

  defp detail_response(result), do: result

  defp valid_timestamp?(ts) when is_integer(ts) and ts > 0,
    do: match?({:ok, _}, DateTime.from_unix(ts, :millisecond))

  defp valid_timestamp?(_), do: false

  def stream(name \\ @name, vid, receiver) do
    with {:ok, %Auth{} = auth} <- fetch_auth(name) do
      TeslaApi.Stream.start_link(auth: auth, vehicle_id: vid, receiver: receiver)
    end
  end

  ## Internals

  def signed_in?(name \\ @name) do
    case fetch_auth(name) do
      {:error, :not_signed_in} -> false
      {:ok, _} -> true
    end
  end

  def sign_in(name \\ @name, args)

  def sign_in(name, %Tokens{} = tokens) do
    case fetch_auth(name) do
      {:error, :not_signed_in} -> GenServer.call(name, {:sign_in, [tokens]}, @timeout)
      {:ok, %Auth{}} -> {:error, :already_signed_in}
    end
  end

  def sign_in(name, {email, password}) do
    case fetch_auth(name) do
      {:error, :not_signed_in} -> GenServer.call(name, {:sign_in, [email, password]}, @timeout)
      {:ok, %Auth{}} -> {:error, :already_signed_in}
    end
  end

  def sign_out(name \\ @name) do
    case fetch_auth(name) do
      {:error, :not_signed_in} -> {:error, :not_signed_in}
      {:ok, %Auth{}} -> GenServer.call(name, :sign_out, @timeout)
    end
  end

  # Callbacks

  @impl true
  def init(opts) do
    name = Keyword.fetch!(opts, :name)

    deps = %{
      auth: Keyword.get(opts, :auth, TeslaMate.Auth),
      vehicles: Keyword.get(opts, :vehicles, Vehicles)
    }

    :ok =
      :fuse.install(
        fuse_name(name),
        {{:standard, 5, :timer.minutes(10)}, {:reset, :timer.hours(9999)}}
      )

    ^name = :ets.new(name, [:named_table, :set, :protected, read_concurrency: true])
    state = %State{name: name, deps: deps}

    state =
      case if(name == @name and TeslaMate.Vehicles.ActivityWindow.configured?(),
             do: nil,
             else: call(deps.auth, :get_tokens)
           ) do
        %Tokens{access: at, refresh: rt} when is_binary(at) and is_binary(rt) ->
          restored_tokens = %Auth{token: at, refresh_token: rt, expires_in: 10 * 60}

          {:ok, state} =
            case refresh_tokens(restored_tokens) do
              {:ok, refreshed_tokens} ->
                :ok = call(deps.auth, :save, [refreshed_tokens])
                true = insert_auth(name, refreshed_tokens)
                schedule_refresh(refreshed_tokens, state)

              {:error, reason} ->
                Logger.warning(
                  "Token refresh failed: #{inspect(TeslaApi.Error.category(reason))}"
                )

                true = insert_auth(name, restored_tokens)
                schedule_refresh(restored_tokens, state)
            end

          state

        %Tokens{access: :error, refresh: :error} ->
          Logger.warning("Could not decrypt API tokens!")
          state

        _ ->
          state
      end

    {:ok, state}
  end

  @impl true
  def handle_call({:sign_in, args}, _, %State{} = state) do
    case args do
      [args, callback] when is_function(callback) -> apply(callback, args)
      [%Tokens{} = t] -> Auth.refresh(%Auth{token: t.access, refresh_token: t.refresh})
    end
    |> case do
      {:ok, %Auth{} = auth} ->
        true = insert_auth(state.name, auth)
        :ok = call(state.deps.auth, :save, [auth])
        :ok = call(state.deps.vehicles, :restart)
        {:ok, state} = schedule_refresh(auth, state)
        :ok = :fuse.reset(fuse_name(state.name))

        {:reply, :ok, state}

      {:ok, {:captcha, captcha, callback}} ->
        wrapped_callback = fn captcha_code ->
          GenServer.call(state.name, {:sign_in, [[captcha_code], callback]}, @timeout)
        end

        {:reply, {:ok, {:captcha, captcha, wrapped_callback}}, state}

      {:ok, {:mfa, devices, callback}} ->
        wrapped_callback = fn device_id, mfa_passcode ->
          GenServer.call(state.name, {:sign_in, [[device_id, mfa_passcode], callback]}, @timeout)
        end

        {:reply, {:ok, {:mfa, devices, wrapped_callback}}, state}

      {:error, %TeslaApi.Error{} = e} ->
        {:reply, {:error, e}, state}
    end
  end

  def handle_call(:expire_auth, _from, %State{name: name} = state) do
    :ets.delete(name, :auth)
    if is_reference(state.refresh_timer), do: Process.cancel_timer(state.refresh_timer)
    {:reply, :ok, %State{state | refresh_timer: nil}}
  end

  def handle_call(:sign_out, _from, %State{name: name} = state) do
    :ets.delete(name, :auth)
    if is_reference(state.refresh_timer), do: Process.cancel_timer(state.refresh_timer)
    :ok = call(state.deps.auth, :delete_tokens)
    :ok = call(state.deps.vehicles, :restart)
    {:reply, :ok, %State{state | refresh_timer: nil}}
  end

  @impl true
  def handle_info(:refresh_auth, %State{name: name} = state) do
    case fetch_auth(name) do
      {:ok, tokens} ->
        Logger.info("Refreshing access token ...")

        case Auth.refresh(tokens) do
          {:ok, refreshed_tokens} ->
            true = insert_auth(name, refreshed_tokens)
            :ok = call(state.deps.auth, :save, [refreshed_tokens])
            {:ok, state} = schedule_refresh(refreshed_tokens, state)
            :ok = :fuse.reset(fuse_name(name))
            {:noreply, state}

          {:error, reason} ->
            Logger.warning("Token refresh failed: #{inspect(TeslaApi.Error.category(reason))}")
            Logger.warning("Retrying in 5 minutes...")

            if is_reference(state.refresh_timer), do: Process.cancel_timer(state.refresh_timer)
            refresh_timer = Process.send_after(self(), :refresh_auth, :timer.minutes(5))

            {:noreply, %State{state | refresh_timer: refresh_timer}}
        end

      {:error, reason} ->
        Logger.warning("Cannot refresh access token: #{inspect(TeslaApi.Error.category(reason))}")
        {:noreply, state}
    end
  end

  def handle_info(_msg, state) do
    Logger.info("#{__MODULE__} / unhandled message")
    {:noreply, state}
  end

  ## Private

  defp refresh_tokens(%Auth{} = tokens) do
    case Application.get_env(:teslamate, :disable_token_refresh, false) do
      true ->
        Logger.info("Token refresh is disabled")
        {:ok, tokens}

      false ->
        with {:ok, %Auth{} = refresh_tokens} <- Auth.refresh(tokens) do
          Logger.info("Refreshed api tokens")
          {:ok, refresh_tokens}
        end
    end
  end

  defp schedule_refresh(%Auth{} = auth, %State{} = state) do
    # Keep malformed or very short expiries from creating a refresh loop.
    ms =
      auth.expires_in
      |> min(div(4_294_967_295, 1000))
      |> Kernel.*(0.75)
      |> round()
      |> max(1)
      |> :timer.seconds()

    duration =
      ms
      |> div(1000)
      |> Convert.sec_to_str()
      |> Enum.reject(&String.ends_with?(&1, "s"))
      |> Enum.join(" ")

    Logger.info("Scheduling token refresh in #{duration}")

    if is_reference(state.refresh_timer), do: Process.cancel_timer(state.refresh_timer)
    refresh_timer = Process.send_after(self(), :refresh_auth, ms)

    {:ok, %State{state | refresh_timer: refresh_timer}}
  end

  defp insert_auth(name, %Auth{} = auth) do
    :ets.insert(name, auth: auth)
  end

  defp fetch_auth(name) do
    case :ets.lookup(name, :auth) do
      [auth: %Auth{} = auth] -> {:ok, auth}
      [] -> {:error, :not_signed_in}
    end
  rescue
    _ in ArgumentError -> {:error, :not_signed_in}
  end

  defp handle_result(result, name) do
    case result do
      {:error, %TeslaApi.Error{reason: :unauthorized}} ->
        :ok = :fuse.melt(fuse_name(name))

        case :fuse.ask(fuse_name(name), :sync) do
          :blown ->
            :ok = GenServer.call(name, :expire_auth, @timeout)
            {:error, :not_signed_in}

          :ok ->
            send(name, :refresh_auth)
            {:error, :unauthorized}
        end

      {:error, %TeslaApi.Error{reason: :too_many_request, message: retry_after}} ->
        Logger.warning("TeslaApi.Error / :too_many_request #{retry_after}")
        {:error, :too_many_request, retry_after}

      {:error, %TeslaApi.Error{reason: reason, env: %{status: status}}} ->
        Logger.warning("Tesla API / #{status} / #{inspect(TeslaApi.Error.category(reason))}")
        {:error, reason}

      {:error, %TeslaApi.Error{reason: reason}} ->
        {:error, reason}

      # Discovery runs before per-car settings or archived status are known.
      # Only the individual collector can decide when it is safe to request details.
      {:ok, vehicles} when is_list(vehicles) ->
        {:ok, vehicles}

      {:ok, %TeslaApi.Vehicle{} = vehicle} ->
        {:ok, vehicle}
    end
  end

  defp fuse_name(name), do: :"#{name}.unauthorized"
end
