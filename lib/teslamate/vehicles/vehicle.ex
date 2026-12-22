defmodule TeslaMate.Vehicles.Vehicle do
  use GenStateMachine

  require Logger

  alias __MODULE__.{Summary, WakeLog}
  alias TeslaMate.TeslaFleet.Activity
  alias TeslaMate.Vehicles.ActivityWindow
  alias TeslaMate.{Vehicles, Api, Log, Locations, Settings, Convert, Repo, Terrain}
  alias TeslaMate.Settings.CarSettings
  alias TeslaMate.Log.Car

  alias TeslaApi.Vehicle.State.{Climate, VehicleState, Drive, Charge, VehicleConfig}
  alias TeslaApi.{Stream, Vehicle}

  import Core.Dependency, only: [call: 3]

  defmodule Data do
    defstruct car: nil,
              last_used: nil,
              last_response: nil,
              last_state_change: nil,
              elevation: nil,
              geofence: nil,
              deps: %{},
              task: nil,
              import?: false,
              window: nil,
              snapshot_retries: 0,
              stream_pid: nil,
              # pre_online_check tracks whether an apparent online event is a real wakeup or a brief
              # subsystem check. Some vehicles (especially MCU2-upgraded cars) wake briefly (~2-3 min)
              # each hour for subsystem checks and report online, but requesting vehicle_data causes a
              # full wakeup (~15 min). The distinguishing signal is the streaming API: power=nil means
              # a subsystem check. Zero or positive idle power alone is not proof of a drive.
              #
              # Values:
              #   :idle             – no pre-online check in progress (default)
              #   :probing          – stream connected, waiting for first power reading
              #   :confirmed_fake   – stream reported power=nil, treating as fake online
              #   :confirmed_real   – motion, charge, telemetry or the confirmation window permits a read
              pre_online_check: :idle,
              online_since: nil,
              confirmed_by: nil,
              wake_log: [],
              status_only?: false,
              awaiting_auth?: false,
              last_activity_check: nil,
              retry_at: nil
  end

  @asleep_interval 30

  @drive_timeout_min 15

  @vin_model_years %{
    "A" => 2010,
    "B" => 2011,
    "C" => 2012,
    "D" => 2013,
    "E" => 2014,
    "F" => 2015,
    "G" => 2016,
    "H" => 2017,
    "J" => 2018,
    "K" => 2019,
    "L" => 2020,
    "M" => 2021,
    "N" => 2022,
    "P" => 2023,
    "R" => 2024,
    "S" => 2025,
    "T" => 2026,
    "V" => 2027,
    "W" => 2028,
    "X" => 2029,
    "Y" => 2030,
    "1" => 2031,
    "2" => 2032,
    "3" => 2033,
    "4" => 2034,
    "5" => 2035,
    "6" => 2036,
    "7" => 2037,
    "8" => 2038,
    "9" => 2039
  }

  # Static
  def interval(env_var, default) do
    System.get_env(env_var)
    |> case do
      nil ->
        default

      interval ->
        case Integer.parse(interval) do
          {n, ""} -> max(n, default)
          _ -> default
        end
    end
  end

  # A brief subsystem check can advertise "online" for 2–3 minutes. Keep
  # using status-only reads unless the car itself confirms activity.
  def wake_confirmation_seconds(%CarSettings{wake_confirm_seconds: seconds})
      when seconds in 0..600, do: seconds

  def wake_confirmation_seconds(%CarSettings{}), do: wake_confirmation_seconds()

  def wake_confirmation_seconds do
    case Integer.parse(System.get_env("POLLING_WAKE_CONFIRM_SECONDS", "180")) do
      {seconds, ""} when seconds in 0..600 -> seconds
      _ -> 180
    end
  end

  def asleep_interval, do: interval("POLLING_ASLEEP_INTERVAL", @asleep_interval)
  def driving_interval, do: interval("POLLING_DRIVING_INTERVAL", 2.5)
  def default_interval, do: interval("POLLING_DEFAULT_INTERVAL", 15)
  def online_interval, do: interval("POLLING_ONLINE_INTERVAL", 60)
  def charging_interval, do: interval("POLLING_CHARGING_INTERVAL", 5)
  def minimum_interval, do: interval("POLLING_MINIMUM_INTERVAL", 0)

  def identify(%Vehicle{display_name: name, vin: vin, vehicle_config: config}) do
    case config do
      %VehicleConfig{
        car_type: type,
        trim_badging: trim_badging,
        exterior_color: exterior_color,
        wheel_type: wheel_type,
        spoiler_type: spoiler_type
      } ->
        trim_badging =
          with str when is_binary(str) <- trim_badging do
            String.upcase(str)
          end

        model =
          with str when is_binary(str) <- type do
            case String.downcase(str) do
              "models" <> _ -> "S"
              "models2" <> _ -> "S"
              "model3" <> _ -> "3"
              "modelx" <> _ -> "X"
              "modely" <> _ -> "Y"
              "lychee" -> "S"
              "tamarind" -> "X"
              _ -> nil
            end
          end

        marketing_name =
          case {model, trim_badging, type} do
            {"S", "100D", "lychee"} -> "LR"
            {"S", "P100D", "lychee"} -> "Plaid"
            {"S", "100D", "models2"} -> "LR+"
            {"3", "P74D", _} -> "LR AWD Performance"
            {"3", "74D", _} -> "LR AWD"
            {"3", "74", _} -> "LR"
            {"3", "62", _} -> "MR"
            {"3", "50", _} -> model_3_base_trim(vin)
            {"X", "100D", "tamarind"} -> "LR"
            {"X", "P100D", "tamarind"} -> "Plaid"
            {"Y", "P74D", _} -> "LR AWD Performance"
            {"Y", "74D", _} -> "LR AWD"
            {"Y", "74", _} -> "LR"
            {"Y", "50", _} -> "SR"
            {_model, _trim, _type} -> nil
          end

        {:ok,
         %{
           model: model,
           name: name,
           trim_badging: trim_badging,
           marketing_name: marketing_name,
           exterior_color: exterior_color,
           spoiler_type: spoiler_type,
           wheel_type: wheel_type
         }}

      nil ->
        {:error, :vehicle_config_not_available}
    end
  end

  # Position 10 of a 17-character VIN encodes the model year. Codes repeat every
  # 30 years; current Tesla VINs are resolved against the 2010-2039 cycle.
  defp vin_model_year(<<_::binary-size(9), code::binary-size(1), _::binary-size(7)>>),
    do: Map.get(@vin_model_years, code)

  defp vin_model_year(_vin), do: nil

  # Model year is only a proxy for the naming change. A MY2021 car renamed or
  # sold later still falls back to SR+ because the API exposes no rename date.
  defp model_3_base_trim(vin) do
    case vin_model_year(vin) do
      year when is_integer(year) and year >= 2022 -> "RWD"
      _year -> "SR+"
    end
  end

  # API

  def child_spec(arg) do
    %{
      id: :"#{__MODULE__}_#{Keyword.fetch!(arg, :car).id}",
      start: {__MODULE__, :start_link, [arg]}
    }
  end

  def start_link(opts) do
    GenStateMachine.start_link(__MODULE__, opts,
      name: Keyword.get_lazy(opts, :name, fn -> :"#{Keyword.fetch!(opts, :car).id}" end)
    )
  end

  def subscribe_to_summary(car_id) do
    Phoenix.PubSub.subscribe(TeslaMate.PubSub, summary_topic(car_id))
  end

  def unsubscribe_from_summary(car_id) do
    Phoenix.PubSub.unsubscribe(TeslaMate.PubSub, summary_topic(car_id))
  end

  def subscribe_to_fetch(car_id) do
    Phoenix.PubSub.subscribe(TeslaMate.PubSub, fetch_topic(car_id))
  end

  def healthy?(car_id) do
    with :ok <- :fuse.ask(fuse_name(:api_error, car_id), :sync),
         :ok <- :fuse.ask(fuse_name(:vehicle_not_found, car_id), :sync) do
      true
    else
      :blown -> false
    end
  end

  def summary(id, timeout \\ 5_000)
  def summary(pid, timeout) when is_pid(pid), do: GenStateMachine.call(pid, :summary, timeout)
  def summary(car_id, timeout), do: GenStateMachine.call(:"#{car_id}", :summary, timeout)

  def busy?(car_id) do
    GenStateMachine.call(:"#{car_id}", :busy?, 500)
  catch
    :exit, _ -> false
  end

  def suspend_logging(car_id) do
    GenStateMachine.call(:"#{car_id}", :suspend_logging)
  end

  def resume_logging(car_id) do
    GenStateMachine.call(:"#{car_id}", :resume_logging)
  end

  # Callbacks

  @impl true
  def init(opts) do
    %Car{settings: %CarSettings{}} = car = Keyword.fetch!(opts, :car)

    deps = %{
      log: Keyword.get(opts, :deps_log, Log),
      api: Keyword.get(opts, :deps_api, Api),
      settings: Keyword.get(opts, :deps_settings, Settings),
      locations: Keyword.get(opts, :deps_locations, Locations),
      vehicles: Keyword.get(opts, :deps_vehicles, Vehicles),
      pubsub: Keyword.get(opts, :deps_pubsub, Phoenix.PubSub)
    }

    last_state_change =
      with %Log.State{start_date: date} <- call(deps.log, :get_current_state, [car]) do
        date
      end

    data = %Data{
      car: car,
      last_used: DateTime.utc_now(),
      last_state_change: last_state_change,
      deps: deps,
      import?: Keyword.get(opts, :import?, false)
    }

    fuses = [
      {:vehicle_not_found, {{:standard, 8, :timer.minutes(20)}, {:reset, :timer.minutes(10)}}},
      {:api_error, {{:standard, 3, :timer.minutes(10)}, {:reset, :timer.minutes(5)}}}
    ]

    for {key, opts} <- fuses do
      name = fuse_name(key, data.car.id)
      :ok = :fuse.install(name, opts)
      :ok = :fuse.circuit_enable(name)
    end

    :ok = call(deps.settings, :subscribe_to_changes, [car])

    if ActivityWindow.configured?() and not data.import? and deps.api == Api do
      Process.flag(:trap_exit, true)
      Phoenix.PubSub.subscribe(TeslaMate.PubSub, "fleet:window:#{car.id}")
      {:ok, :start, %{data | window: ActivityWindow.new()}}
    else
      if car.fleet_api and not data.import? do
        Phoenix.PubSub.subscribe(TeslaMate.PubSub, "fleet:activity:#{car.id}")
      end

      {:ok, :start, data, {:next_event, :internal, :fetch}}
    end
  end

  ## Calls

  ### Summary

  def handle_event({:call, from}, :summary, state, %Data{last_response: vehicle} = data) do
    summary =
      Summary.into(vehicle, %{
        state: state,
        checking_activity: not is_nil(data.online_since),
        since: data.last_state_change,
        healthy?: healthy?(data.car.id),
        elevation: data.elevation,
        geofence: data.geofence,
        car: data.car
      })

    # Include local diagnostics only in a direct read, never in the
    # high-frequency PubSub/MQTT stream or the telemetry database.
    summary = if data.wake_log == [], do: summary, else: %{summary | wake_log: data.wake_log}
    {:keep_state_and_data, {:reply, from, summary}}
  end

  ### Busy?

  def handle_event({:call, from}, :busy?, _state, %Data{task: task}) do
    {:keep_state_and_data, {:reply, from, task != nil}}
  end

  # Manual controls never act as evidence of activity.
  def handle_event({:call, from}, command, _, %Data{window: %ActivityWindow{}})
      when command in [:resume_logging, :suspend_logging] do
    {:keep_state_and_data, {:reply, from, {:error, :activity_only}}}
  end

  ### resume_logging

  # The previous :online state may be minutes old. Requesting a resume is
  # not evidence that the car is awake. Re-enter the normal probe, including
  # Retry-After and the single in-flight request limit, before reading details.
  def handle_event({:call, from}, :resume_logging, {:suspended, _}, %Data{} = data) do
    Logger.info("Resuming status checks", car_id: data.car.id)
    data = %{reset_probe(data) | last_used: DateTime.utc_now(), status_only?: is_nil(data.task)}
    {:next_state, :start, data, [{:reply, from, :ok}, {:next_event, :internal, :fetch}]}
  end

  def handle_event({:call, from}, :resume_logging, {state, _interval}, data)
      when state in [:asleep, :offline] do
    Logger.info("Expecting imminent wakeup. Increasing polling frequency ...",
      car_id: data.car.id
    )

    {:next_state, {state, 1}, data, [{:reply, from, :ok}, {:next_event, :internal, :fetch}]}
  end

  def handle_event({:call, from}, :resume_logging, _state, %Data{} = data) do
    {:keep_state, %{data | last_used: DateTime.utc_now()}, {:reply, from, :ok}}
  end

  ### suspend_logging

  def handle_event({:call, from}, :suspend_logging, {:offline, _}, _data) do
    {:keep_state_and_data, {:reply, from, :ok}}
  end

  def handle_event({:call, from}, :suspend_logging, {:asleep, _}, _data) do
    {:keep_state_and_data, {:reply, from, :ok}}
  end

  def handle_event({:call, from}, :suspend_logging, {:suspended, _}, _data) do
    {:keep_state_and_data, {:reply, from, :ok}}
  end

  def handle_event({:call, from}, :suspend_logging, {:driving, _, _}, _data) do
    {:keep_state_and_data, {:reply, from, {:error, :vehicle_not_parked}}}
  end

  def handle_event({:call, from}, :suspend_logging, {:updating, _}, _data) do
    {:keep_state_and_data, {:reply, from, {:error, :update_in_progress}}}
  end

  def handle_event({:call, from}, :suspend_logging, {:charging, _}, _data) do
    {:keep_state_and_data, {:reply, from, {:error, :charging_in_progress}}}
  end

  # A postponed call is only retried on a state change. Startup errors can
  # leave the state unchanged indefinitely, so return a bounded, retryable
  # response instead of running a stale pause command after the caller left.
  def handle_event({:call, from}, :suspend_logging, state, %Data{task: %Task{}})
      when state in [:start, :online] do
    {:keep_state_and_data, {:reply, from, {:error, :busy}}}
  end

  def handle_event({:call, from}, :suspend_logging, :start, _data) do
    {:keep_state_and_data, {:reply, from, {:error, :collector_unavailable}}}
  end

  def handle_event({:call, from}, :suspend_logging, :online, %Data{car: car} = data) do
    if retry_pending?(data) do
      {:keep_state_and_data, {:reply, from, {:error, :too_many_request}}}
    else
      pause_online(from, car, data)
    end
  end

  # Re-authorizing Fleet should resume a stopped collector, without
  # disturbing healthy cars, rate limits or their ongoing trips.
  def handle_event(:cast, :authorized, :start, %Data{awaiting_auth?: true} = data) do
    :ok = :fuse.circuit_enable(fuse_name(:api_error, data.car.id))
    {:keep_state, %{data | awaiting_auth?: false}, {:next_event, :internal, :fetch}}
  end

  def handle_event(:cast, :authorized, _state, _data), do: :keep_state_and_data

  ## Info

  # With a Fleet receiver we can be completely idle until a real vehicle
  # message arrives. The only timer in standby is local housekeeping.
  def handle_event(
        :info,
        {:fleet_signal, signal, at},
        state,
        %Data{window: %ActivityWindow{} = prior} = data
      ) do
    window = ActivityWindow.observe(prior, signal, at)
    data = %{data | window: window}

    cond do
      window == prior ->
        :keep_state_and_data

      not ActivityWindow.open?(window) ->
        stop_activity(state, %{data | window: %{window | activity: prior.activity}}, :resting)

      not ActivityWindow.open?(prior) and is_nil(data.task) ->
        Activity.record(data.car.id, "capture_start", "collector")
        {:keep_state, data, [{:next_event, :internal, :fetch}, deadline_timer(window)]}

      true ->
        if window.activity == :tail and prior.activity != :tail,
          do: Activity.record(data.car.id, "capture_tail", "collector")

        {:keep_state, data, deadline_timer(window)}
    end
  end

  def handle_event(
        {:timeout, :fleet_deadline},
        :close_window,
        state,
        %Data{window: %ActivityWindow{} = window} = data
      ) do
    if ActivityWindow.open?(window),
      do: {:keep_state_and_data, deadline_timer(window)},
      else: stop_activity(state, data, :finished)
  end

  def handle_event(
        :info,
        {ref, result},
        state,
        %Data{window: %ActivityWindow{} = window, task: %Task{ref: ref}} = data
      )
      when is_reference(ref) do
    data = %{data | task: nil}

    with {:ok, vehicle} <- result,
         {:ok, updated} <- ActivityWindow.snapshot(window, vehicle) do
      if updated.activity == :tail and window.activity != :tail,
        do: Activity.record(data.car.id, "capture_tail", "collector")

      {:keep_state, %{data | window: updated, last_response: vehicle, snapshot_retries: 0},
       [
         broadcast_fetch(false),
         deadline_timer(updated),
         {:next_event, :internal, {:update, {:online, vehicle}}}
       ]}
    else
      {:error, :resting} -> stop_activity(state, data, :resting)
      {:error, :rate_limited} -> stop_activity(state, data, :rate_limited)
      {:error, :authorization_expired} -> stop_activity(state, data, :auth)
      {:error, :permission_denied} -> stop_activity(state, data, :scope)
      {:error, {:http, 408}} -> stop_activity(state, data, :unavailable)
      {:error, {:http, code}} when code in 500..599 -> retry_activity(state, data, :network)
      {:error, :network_error} -> retry_activity(state, data, :network)
      {:error, :incomplete_vehicle_data} -> retry_activity(state, data, :missing)
      :stop -> stop_activity(state, data, :missing)
      _ -> stop_activity(state, data, :failed)
    end
  end

  # A valid, newly persisted BMS transition can shorten the scheduled
  # suspension. Check light status first and recheck telemetry before details.
  def handle_event(
        :info,
        :fleet_activity,
        {state, _},
        %Data{car: %Car{fleet_api: true}, task: nil} = data
      )
      when state in [:asleep, :offline, :suspended] do
    now = System.monotonic_time(:millisecond)

    if is_nil(data.last_activity_check) or now - data.last_activity_check >= 30_000 do
      {:keep_state, %{data | last_activity_check: now, status_only?: true},
       {:next_event, :internal, :fetch}}
    else
      :keep_state_and_data
    end
  end

  def handle_event(:info, :fleet_activity, _state, _data), do: :keep_state_and_data

  def handle_event(:info, {ref, fetch_result}, state, %Data{task: %Task{ref: ref}} = data)
      when is_reference(ref) do
    data = %Data{data | task: nil}

    # Backoff, auth failures and missing responses break continuous evidence.
    data =
      case fetch_result do
        {:ok, %Vehicle{state: "online"}} -> data
        {:ok, %Vehicle{state: "asleep"}} -> reset_probe(data, :asleep)
        {:ok, %Vehicle{state: "offline"}} -> reset_probe(data, :offline)
        {:error, :too_many_request, _} -> reset_probe(data, :rate_limited)
        _ -> reset_probe(data)
      end

    case fetch_result do
      {:ok, %Vehicle{state: "online"} = vehicle} ->
        case {vehicle, data} do
          {%Vehicle{drive_state: %Drive{timestamp: now}},
           %Data{last_response: %Vehicle{drive_state: %Drive{timestamp: last}}}}
          when is_number(now) and is_number(last) and now < last ->
            Logger.warning("Discarded stale fetch result (#{now} < #{last})", car_id: data.car.id)
            retry_stale(state, data)

          # Handle fetch of vehicle_data
          {%Vehicle{
             drive_state: %Drive{},
             charge_state: %Charge{},
             climate_state: %Climate{},
             vehicle_state: %VehicleState{},
             vehicle_config: %VehicleConfig{}
           }, %Data{}} ->
            log_service_mode_transition(data.last_response, vehicle, data.car.id)

            {:keep_state, reset_probe(%Data{data | last_response: vehicle}),
             [broadcast_fetch(false), {:next_event, :internal, {:update, {:online, vehicle}}}]}

          {%Vehicle{}, %Data{}} ->
            observe_online(state, vehicle, data)
        end

      {:ok, %Vehicle{state: state} = vehicle} when state in ["offline", "asleep"] ->
        # disconnect stream in case we started it to detect real online
        # (in that case we won't go through Start / :offline or Start / :asleep)
        :ok = disconnect_stream(data)

        %Data{} =
          data =
          with %Data{last_response: nil} <- data do
            {last_response, geofence} = restore_last_known_values(vehicle, data)
            %Data{data | last_response: last_response, geofence: geofence}
          end

        {:keep_state, %Data{data | pre_online_check: :idle, stream_pid: nil},
         [
           broadcast_fetch(false),
           {:next_event, :internal, {:update, {String.to_existing_atom(state), vehicle}}}
         ]}

      {:ok, %Vehicle{}} ->
        Logger.warning("Error / unknown vehicle state", car_id: data.car.id)

        {:keep_state, data, [broadcast_fetch(false), schedule_fetch(data)]}

      {:error, :incomplete_vehicle_data} ->
        Logger.warning("Discarded incomplete fetch result", car_id: data.car.id)
        retry_stale(state, backoff(data, asleep_interval()))

      {:error, :import_complete} when data.import? ->
        {:keep_state, data, broadcast_fetch(false)}

      {:error, :closed} ->
        Logger.warning("Error / connection closed", car_id: data.car.id)
        {:keep_state, data, [broadcast_fetch(false), schedule_fetch(5, data)]}

      {:error, :vehicle_in_service} ->
        Logger.info("Vehicle is currently in service", car_id: data.car.id)

        case state do
          {:driving, _, %Log.Drive{} = drive} ->
            {:ok, %Log.Drive{distance: km, duration_min: min}} =
              call(data.deps.log, :close_drive, [drive])

            :ok = disconnect_stream(data)

            Logger.info("Driving / Aborted / #{km && round(km)} km – #{min} min",
              car_id: data.car.id
            )

            {:next_state, :start, %Data{data | last_used: DateTime.utc_now()},
             [
               broadcast_fetch(false),
               broadcast_summary(),
               schedule_fetch(online_interval(), data)
             ]}

          _ ->
            {:keep_state, data, [broadcast_fetch(false), schedule_fetch(online_interval(), data)]}
        end

      {:error, :not_signed_in} ->
        Logger.error("Error / not_signed_in", car_id: data.car.id)

        :ok = fuse_name(:api_error, data.car.id) |> :fuse.circuit_disable()

        :ok = disconnect_stream(data)

        {:next_state, :start, %{data | awaiting_auth?: true, stream_pid: nil},
         [broadcast_fetch(false), broadcast_summary()]}

      {:error, :vehicle_not_found} ->
        Logger.error("Error / :vehicle_not_found", car_id: data.car.id)

        fuse_name = fuse_name(:vehicle_not_found, data.car.id)
        :ok = :fuse.melt(fuse_name(:api_error, data.car.id))
        :ok = :fuse.melt(fuse_name)

        actions = [broadcast_fetch(false), broadcast_summary()]

        if :fuse.ask(fuse_name, :sync) == :blown do
          task =
            Task.async(fn ->
              {:rediscovered, call(data.deps.vehicles, :rediscover, [data.car])}
            end)

          {:keep_state, %{data | task: task}, actions}
        else
          {:keep_state, data, [schedule_fetch(30, data) | actions]}
        end

      {:rediscovered, {:ok, %Car{id: id} = car}} when id == data.car.id ->
        :ok = :fuse.reset(fuse_name(:vehicle_not_found, id))
        :ok = :fuse.reset(fuse_name(:api_error, id))
        :ok = disconnect_stream(data)
        Logger.info("Vehicle identifiers updated", car_id: id)

        {:keep_state, %{data | car: car, stream_pid: nil, status_only?: true},
         [broadcast_summary(), schedule_fetch(0, data)]}

      {:rediscovered, error} ->
        seconds =
          case error do
            {:error, :too_many_request, seconds} -> max(seconds, 600)
            _ -> 600
          end

        {:keep_state, backoff(data, seconds),
         [broadcast_summary(), schedule_fetch(seconds, data)]}

      {:error, :too_many_request, retry_after} ->
        Logger.error("Too many request / Retry after #{retry_after} seconds", car_id: data.car.id)

        {:keep_state, backoff(data, retry_after),
         [broadcast_fetch(false), broadcast_summary(), schedule_fetch(retry_after, data)]}

      {:error, reason} ->
        Logger.error("Error / #{inspect(TeslaApi.Error.category(reason))}", car_id: data.car.id)

        unless reason in [:timeout, :unauthorized] do
          :ok = fuse_name(:api_error, data.car.id) |> :fuse.melt()
        end

        interval =
          case state do
            {:driving, _, _} -> 10
            {:charging, _} -> 15
            :online -> 20
            _ -> 30
          end

        {:keep_state, data,
         [broadcast_fetch(false), broadcast_summary(), schedule_fetch(interval, data)]}
    end
  end

  ### Streaming API

  #### sleep or offline
  def handle_event(:info, {:stream, %Stream.Data{} = sample}, {state, _}, %Data{} = data)
      when state in [:asleep, :offline] do
    cond do
      not streaming?(data) or not fresh_sample?(sample) or stale?(sample, data.last_response) ->
        :keep_state_and_data

      is_nil(sample.power) ->
        {:keep_state, %{data | pre_online_check: :confirmed_fake, confirmed_by: nil}}

      (sample.shift_state in ~w(D N R) or (is_number(sample.speed) and sample.speed > 0) or
         (is_number(sample.power) and sample.power < 0)) and
          data.pre_online_check != :confirmed_real ->
        Logger.info("Vehicle activity confirmed by stream", car_id: data.car.id)

        {:keep_state, %{data | pre_online_check: :confirmed_real, confirmed_by: :stream},
         schedule_fetch(0, data)}

      true ->
        :keep_state_and_data
    end
  end

  def handle_event(:info, {:stream, :inactive}, {state, _}, %Data{} = data)
      when state in [:asleep, :offline] do
    # A quiet stream carries no new evidence. Keep an explicit nil-power
    # veto, or continue counting consecutive light online observations.
    {:keep_state, data}
  end

  #### Online

  def handle_event(:info, {:stream, %Stream.Data{} = stream_data}, :online, data) do
    stale_stream_data? = stale?(stream_data, data.last_response)

    case stream_data do
      %Stream.Data{} when stale_stream_data? ->
        Logger.warning("Online / Received stale stream data",
          car_id: data.car.id
        )

        :keep_state_and_data

      %Stream.Data{shift_state: shift_state} when shift_state in ~w(D N R) ->
        Logger.info("Online / Drive detected by stream (#{shift_state})", car_id: data.car.id)

        %{elevation: elevation} = position = create_position(stream_data, data)
        {drive, data} = start_drive(position, data)

        vehicle = merge(data.last_response, stream_data, time: true)

        {:next_state, {:driving, :available, drive},
         %Data{data | last_response: vehicle, elevation: elevation},
         [broadcast_summary(), schedule_fetch(0, data)]}

      %Stream.Data{shift_state: nil, power: power} when is_number(power) and power < 0 ->
        vehicle = merge(data.last_response, stream_data, time: true)

        # Only detect as charging if we are not doing something else while plugged in.
        # In case we are doing both charging and other thing a normal fetch will discover it later
        case {vehicle} do
          {%Vehicle{climate_state: %Climate{is_preconditioning: true}}} ->
            :keep_state_and_data

          {%Vehicle{climate_state: %Climate{climate_keeper_mode: "dog"}}} ->
            :keep_state_and_data

          {%Vehicle{}} ->
            Logger.info("Online / Charging detected: #{power} kW", car_id: data.car.id)
            {:keep_state_and_data, schedule_fetch(0, data)}
        end

      %Stream.Data{} ->
        :keep_state_and_data
    end
  end

  #### Driving

  def handle_event(
        :info,
        {:stream, %Stream.Data{} = stream_data},
        {:driving, status, drv},
        %Data{} = data
      ) do
    case {status, stream_data} do
      {:available, %Stream.Data{shift_state: shift_state}} when shift_state in ~w(D N R) ->
        {elevation, geofence} =
          Repo.checkout(fn ->
            {:ok, %{elevation: elevation} = position} =
              call(data.deps.log, :insert_position, [drv, create_position(stream_data, data)])

            geofence =
              call(data.deps.locations, :find_geofence, [Map.put(position, :car_id, data.car.id)])

            {elevation, geofence}
          end)

        vehicle = merge(data.last_response, stream_data)
        now = DateTime.utc_now()

        {:keep_state,
         %{
           data
           | last_used: now,
             last_response: vehicle,
             elevation: elevation,
             geofence: geofence
         }, broadcast_summary()}

      {_status, %Stream.Data{}} ->
        {:keep_state_and_data, schedule_fetch(0, data)}
    end
  end

  #### Suspended

  def handle_event(
        :info,
        {:stream, %Stream.Data{} = stream_data},
        {:suspended, prev_state},
        %Data{} = data
      ) do
    stale_stream_data? =
      not streaming?(data) or not fresh_sample?(stream_data) or
        stale?(stream_data, data.last_response)

    case stream_data do
      %Stream.Data{} when stale_stream_data? ->
        Logger.warning("Suspended / Received stale stream data",
          car_id: data.car.id
        )

        :keep_state_and_data

      %Stream.Data{shift_state: shift_state} when shift_state in ~w(D N R) ->
        Logger.info("Suspended / Drive detected by stream (#{shift_state})", car_id: data.car.id)

        data = reset_probe(data, :stream)
        %{elevation: elevation} = position = create_position(stream_data, data)
        {drive, data} = start_drive(position, data)

        vehicle = merge(data.last_response, stream_data, time: true)

        {:next_state, {:driving, :available, drive},
         %Data{data | last_response: vehicle, elevation: elevation},
         [broadcast_summary(), schedule_fetch(0, data)]}

      %Stream.Data{shift_state: s, power: power}
      when s in [nil, "P"] and is_number(power) and power < 0 ->
        Logger.info("Suspended / Charging detected: #{power} kW", car_id: data.car.id)
        data = reset_probe(data, :stream)

        {:next_state, prev_state, %{data | last_used: DateTime.utc_now()},
         schedule_fetch(0, data)}

      %Stream.Data{shift_state: s, power: power}
      when s in [nil, "P"] and is_number(power) and power > 0 ->
        Logger.info("Suspended / Usage detected: #{power} kW", car_id: data.car.id)
        data = reset_probe(data, :stream)

        # update power to be used in can_fall_asleep / try_to_suspend
        vehicle = merge(data.last_response, stream_data, time: true)

        {:next_state, prev_state,
         %Data{data | last_response: vehicle, last_used: DateTime.utc_now()},
         schedule_fetch(0, data)}

      %Stream.Data{} ->
        :keep_state_and_data
    end
  end

  def handle_event(:info, {:stream, :inactive}, {:suspended, _prev_state}, data) do
    # Route this status check through the same one-in-flight and backoff
    # controls as scheduled reads.
    {:keep_state, %{data | status_only?: true}, {:next_event, :internal, :fetch}}
  end

  #### Rest

  def handle_event(:info, {:stream, msg}, _state, %Data{stream_pid: pid} = data)
      when msg in [:too_many_disconnects, :tokens_expired] and is_pid(pid) do
    Logger.info("Creating new connection … ", car_id: data.car.id)

    ref = Process.monitor(data.stream_pid)
    :ok = disconnect_stream(data)

    receive do
      {:DOWN, ^ref, :process, _object, _reason} -> :ok
    after
      1000 -> :continue
    end

    {:keep_state, %{data | stream_pid: try_stream(data)}}
  end

  def handle_event(:info, {:stream, msg}, _state, data)
      when msg in [:vehicle_offline] do
    Logger.warning("Stream reports vehicle as offline, fetching vehicle state ...",
      car_id: data.car.id
    )

    {:keep_state, %{reset_probe(data) | status_only?: true}, schedule_fetch(0, data)}
  end

  def handle_event(:info, {:stream, _sample}, _state, _data) do
    :keep_state_and_data
  end

  ###

  def handle_event(:info, {ref, result}, _state, data) when is_reference(ref) do
    unless match?({:ok, %Vehicle{}}, result) do
      Logger.info("Ignoring a late fetch result", car_id: data.car.id)
    end

    :keep_state_and_data
  end

  def handle_event(:info, {:DOWN, r, :process, _, :normal}, _, %Data{task: %Task{ref: r}} = data) do
    Logger.warning("Cleared data.task!", car_id: data.car.id)
    {:keep_state, %Data{data | task: nil}}
  end

  def handle_event(:info, {:DOWN, _ref, :process, _pid, :normal}, _state, _data) do
    :keep_state_and_data
  end

  # On an abnormal exit no task may restart a fetch on its own.
  def handle_event(
        :info,
        {:DOWN, ref, :process, _, _},
        state,
        %Data{window: %ActivityWindow{}, task: %Task{ref: ref}} = data
      ) do
    stop_activity(state, %{data | task: nil}, :failed)
  end

  def handle_event(:info, {:EXIT, _, _}, _, %Data{window: %ActivityWindow{}}),
    do: :keep_state_and_data

  def handle_event(:info, %CarSettings{} = settings, state, %Data{} = data) do
    Logger.debug("Received settings: #{inspect(settings, pretty: true)}", car_id: data.car.id)

    state =
      case state do
        s when is_tuple(s) -> elem(s, 0)
        s when is_atom(s) -> s
      end

    stream_pid =
      case {settings, state, data} do
        {%CarSettings{use_streaming_api: false}, _state, %Data{stream_pid: pid}}
        when is_pid(pid) ->
          :ok = disconnect_stream(data)
          nil

        {%CarSettings{use_streaming_api: true}, _state, %Data{stream_pid: pid}}
        when is_pid(pid) ->
          pid

        {%CarSettings{use_streaming_api: true}, state, %Data{stream_pid: nil}}
        when state in [:online, :driving, :suspended] ->
          try_stream(data)

        {%CarSettings{}, _state, %Data{}} ->
          nil
      end

    data =
      if settings.use_streaming_api != data.car.settings.use_streaming_api,
        do: reset_probe(data),
        else: data

    {:keep_state, %{data | car: Map.put(data.car, :settings, settings), stream_pid: stream_pid}}
  end

  def handle_event(:info, _message, _state, data) do
    Logger.info("Unhandled collector message", car_id: data.car.id)
    :keep_state_and_data
  end

  ## Internal Events

  ### Fetch

  @impl true
  def handle_event(
        event,
        :fetch,
        state,
        %Data{window: %ActivityWindow{} = window, task: nil} = data
      )
      when event in [:state_timeout, :internal] do
    if ActivityWindow.open?(window) do
      car = data.car
      task = Task.async(fn -> TeslaMate.TeslaFleet.active_snapshot(car, window.deadline) end)
      {:keep_state, %{data | task: task}, broadcast_fetch(true)}
    else
      stop_activity(state, data, :finished)
    end
  end

  def handle_event(event, :fetch, _state, %Data{awaiting_auth?: true})
      when event in [:state_timeout, :internal], do: :keep_state_and_data

  def handle_event(event, :fetch, state, %Data{task: nil} = data)
      when event in [:state_timeout, :internal] do
    if retry_pending?(data) do
      wait = max(data.retry_at - System.monotonic_time(:millisecond), 0)
      {:keep_state, reset_probe(data), {:state_timeout, wait, :fetch}}
    else
      task = Task.async(fn -> fetch(data, expected_state: state) end)
      # Consume confirmation once. A 408 followed by a light "online"
      # response must start a new probe, never loop on vehicle_data.
      data =
        if data.pre_online_check == :confirmed_real and not data.status_only?,
          do: reset_probe(data, data.confirmed_by || :stream),
          else: data

      {:keep_state, %{data | task: task, status_only?: false, retry_at: nil},
       broadcast_fetch(true)}
    end
  end

  def handle_event(event, :fetch, _state, %Data{task: %Task{}} = data)
      when event in [:state_timeout, :internal] do
    Logger.info("Fetch already in progress ...", car_id: data.car.id)
    :keep_state_and_data
  end

  def handle_event(:internal, :broadcast_summary, state, %Data{last_response: vehicle} = data) do
    payload =
      Summary.into(vehicle, %{
        state: state,
        checking_activity: not is_nil(data.online_since),
        since: data.last_state_change,
        healthy?: healthy?(data.car.id),
        elevation: data.elevation,
        geofence: data.geofence,
        car: data.car
      })

    :ok =
      call(data.deps.pubsub, :broadcast, [TeslaMate.PubSub, summary_topic(data.car.id), payload])

    :keep_state_and_data
  end

  ### Broadcast Fetch

  def handle_event(:internal, {:broadcast_fetch, status}, _state, data) do
    :ok =
      call(data.deps.pubsub, :broadcast, [
        TeslaMate.PubSub,
        fetch_topic(data.car.id),
        {:status, status}
      ])

    :keep_state_and_data
  end

  ### Store Position

  def handle_event({:timeout, :store_position}, :store_position, state, data)
      when state == :online or (is_tuple(state) and elem(state, 0) == :charging) do
    Logger.debug("Storing position ...", car_id: data.car.id)

    {:ok, _pos} =
      call(data.deps.log, :insert_position, [data.car, create_position(data.last_response, data)])

    {:keep_state_and_data, schedule_position_storing()}
  end

  def handle_event({:timeout, :store_position}, :store_position, _state, _data) do
    :keep_state_and_data
  end

  ### Update

  #### :start

  def handle_event(:internal, {:update, {:asleep, vehicle}}, :start, %Data{} = data) do
    Logger.info("Start / :asleep", car_id: data.car.id)

    {:ok, %Log.State{start_date: last_state_change}} =
      call(data.deps.log, :start_state, [data.car, :asleep, date_opts(vehicle)])

    :ok = disconnect_stream(data)

    {:next_state, {:asleep, asleep_interval()},
     %{data | last_state_change: last_state_change, stream_pid: nil, pre_online_check: :idle},
     [broadcast_summary(), schedule_fetch(asleep_interval(), data)]}
  end

  def handle_event(:internal, {:update, {:offline, vehicle}}, :start, %Data{} = data) do
    Logger.info("Start / :offline", car_id: data.car.id)

    {:ok, %Log.State{start_date: last_state_change}} =
      call(data.deps.log, :start_state, [data.car, :offline, date_opts(vehicle)])

    :ok = disconnect_stream(data)

    {:next_state, {:offline, asleep_interval()},
     %{data | last_state_change: last_state_change, stream_pid: nil, pre_online_check: :idle},
     [broadcast_summary(), schedule_fetch(asleep_interval(), data)]}
  end

  def handle_event(:internal, {:update, {:online, vehicle}} = evt, :start, %Data{} = data) do
    Logger.info("Start / :online", car_id: data.car.id)

    {:ok, attrs} = identify(vehicle)
    attrs = Map.reject(attrs, fn {_key, value} -> value in [nil, ""] end)

    opts =
      case data do
        %Data{import?: true} -> [preload: []]
        %Data{} -> [preload: [:settings]]
      end

    {:ok, {car, last_state_change, geofence}} =
      Repo.transaction(fn ->
        {:ok, car} = call(data.deps.log, :update_car, [data.car, attrs, opts])

        synchronize_updates(vehicle, data)

        {:ok, %Log.State{start_date: last_state_change}} =
          call(data.deps.log, :start_state, [car, :online, date_opts(vehicle)])

        {:ok, pos} = call(data.deps.log, :insert_position, [car, create_position(vehicle, data)])
        geofence = call(data.deps.locations, :find_geofence, [Map.put(pos, :car_id, data.car.id)])

        {car, last_state_change, geofence}
      end)

    stream_pid =
      case data do
        %Data{stream_pid: nil, car: %Car{settings: %CarSettings{use_streaming_api: true}}} ->
          try_stream(data)

        %Data{stream_pid: pid} when is_pid(pid) ->
          pid

        %Data{} ->
          nil
      end

    {:next_state, :online,
     %{
       data
       | car: car,
         last_state_change: last_state_change,
         geofence: geofence,
         stream_pid: stream_pid
     }, [broadcast_summary(), {:next_event, :internal, evt}, schedule_position_storing()]}
  end

  #### :online

  def handle_event(:internal, {:update, {event, _vehicle}} = update, :online, data)
      when event in [:offline, :asleep] do
    # Keep the historical import event sequence unchanged.
    confirm_status(data, update)
  end

  def handle_event(:internal, {:update, {:online, vehicle}}, state, %Data{} = data)
      when state == :online or (is_tuple(state) and elem(state, 0) == :suspended) do
    alias TeslaApi.Vehicle, as: V

    if match?({:suspended, _}, state) do
      duration_str =
        DateTime.utc_now()
        |> diff_seconds(data.last_used)
        |> Convert.sec_to_str()
        |> Enum.reject(&String.ends_with?(&1, "s"))
        |> Enum.join(" ")

      Logger.info("Vehicle is still online. Falling asleep for: #{duration_str}",
        car_id: data.car.id
      )
    end

    case vehicle do
      %V{vehicle_state: %VehicleState{timestamp: ts, software_update: %{status: "installing"}}} ->
        Logger.info("Update / Start", car_id: data.car.id)

        {:ok, update} =
          call(data.deps.log, :start_update, [data.car, [date: parse_timestamp(ts)]])

        :ok = disconnect_stream(data)

        {:next_state, {:updating, update},
         %{
           data
           | last_state_change: DateTime.utc_now(),
             last_used: DateTime.utc_now(),
             stream_pid: nil
         }, [broadcast_summary(), schedule_fetch(15, data)]}

      %V{drive_state: %Drive{shift_state: shift_state}} when shift_state in ~w(D N R) ->
        Logger.info("Drive detected by polling (#{shift_state})", car_id: data.car.id)

        {drive, data} = start_drive(create_position(vehicle, data), data)
        interval = if streaming?(data), do: default_interval(), else: driving_interval()

        {:next_state, {:driving, :available, drive}, data,
         [
           broadcast_summary(),
           schedule_collection(interval, data)
         ]}

      %V{charge_state: %Charge{charging_state: charging_state, battery_level: lvl}}
      when charging_state in ["Starting", "Charging"] ->
        position = create_position(vehicle, data)

        {:ok, cproc} =
          Repo.transaction(fn ->
            {:ok, cproc} =
              call(data.deps.log, :start_charging_process, [
                data.car,
                position,
                [lookup_address: !data.import?]
              ])

            :ok = insert_charge(cproc, vehicle, data)

            cproc
          end)

        Logger.info("Charging / SOC: #{lvl}%", car_id: data.car.id)

        :ok = disconnect_stream(data)

        {:next_state, {:charging, cproc},
         %Data{
           data
           | last_state_change: DateTime.utc_now(),
             last_used: DateTime.utc_now(),
             stream_pid: nil
         }, [broadcast_summary(), schedule_collection(5, data), schedule_position_storing()]}

      _ when not is_nil(data.window) ->
        {:keep_state, data, [broadcast_summary(), schedule_collection(15, data)]}

      _ ->
        try_to_suspend(vehicle, state, data)
    end
  end

  #### :suspended

  def handle_event(:internal, {:update, {state, _}} = event, {:suspended, _}, data)
      when state in [:asleep, :offline] do
    {:next_state, :start, data, {:next_event, :internal, event}}
  end

  #### :charging

  def handle_event(:internal, {:update, {:offline, _vehicle}}, {:charging, _}, data) do
    Logger.warning("Vehicle went offline while charging", car_id: data.car.id)

    {:keep_state, %{data | status_only?: not data.import?},
     schedule_fetch(asleep_interval(), data)}
  end

  def handle_event(:internal, {:update, {:asleep, _vehicle}} = event, {:charging, cproc}, data) do
    Logger.warning("Vehicle went asleep while charging (?)", car_id: data.car.id)

    {:ok, _} = call(data.deps.log, :complete_charging_process, [cproc])
    Logger.info("Charging / Aborted", car_id: data.car.id)

    {:next_state, :start, data, {:next_event, :internal, event}}
  end

  def handle_event(:internal, {:update, {:online, vehicle}}, {:charging, cproc}, %Data{} = data) do
    data = %{data | last_used: DateTime.utc_now()}

    case vehicle do
      %Vehicle{charge_state: %Charge{charging_state: charging_state}}
      when charging_state in ["Starting", "Charging"] ->
        :ok = insert_charge(cproc, vehicle, data)

        interval =
          vehicle.charge_state
          |> Map.get(:charger_power)
          |> determince_interval()

        {:next_state, {:charging, cproc}, data,
         [broadcast_summary(), schedule_collection(interval, data)]}

      %Vehicle{charge_state: %Charge{charging_state: state}} ->
        Repo.transaction(fn ->
          {:ok, _} =
            call(data.deps.log, :insert_position, [data.car, create_position(vehicle, data)])

          :ok = insert_charge(cproc, vehicle, data)

          {:ok, %Log.ChargingProcess{duration_min: duration, charge_energy_added: added}} =
            call(data.deps.log, :complete_charging_process, [cproc])

          Logger.info("Charging / #{state} / #{added} kWh – #{duration} min", car_id: data.car.id)
        end)

        {:next_state, :start, data, {:next_event, :internal, {:update, {:online, vehicle}}}}
    end
  end

  #### :driving

  #### msg: :offline

  def handle_event(
        :internal,
        {:update, {:offline, _}},
        {:driving, :available, drive},
        %Data{} = data
      ) do
    Logger.warning("Vehicle went offline while driving", car_id: data.car.id)

    {:next_state, {:driving, {:unavailable, 0}, drive}, %{data | last_used: DateTime.utc_now()},
     schedule_fetch(5, data)}
  end

  def handle_event(
        :internal,
        {:update, {:offline, _}},
        {:driving, {:unavailable, n}, drv},
        %Data{} = data
      )
      when n < 15 do
    {:next_state, {:driving, {:unavailable, n + 1}, drv}, %{data | last_used: DateTime.utc_now()},
     schedule_fetch(5, data)}
  end

  def handle_event(
        :internal,
        {:update, {:offline, _}},
        {:driving, {:unavailable, _n}, drv},
        %Data{} = data
      ) do
    {:next_state, {:driving, {:offline, data.last_response}, drv},
     %{data | last_used: DateTime.utc_now()}, [broadcast_summary(), schedule_fetch(30, data)]}
  end

  def handle_event(
        :internal,
        {:update, {:offline, _}},
        {:driving, {:offline, _last}, nil},
        %Data{} = data
      ) do
    {:next_state, :start, %Data{data | last_used: DateTime.utc_now()}, schedule_fetch(data)}
  end

  def handle_event(
        :internal,
        {:update, {:offline, _}},
        {:driving, {:offline, last}, drive},
        %Data{} = data
      ) do
    offline_since = parse_timestamp(last.drive_state.timestamp)

    case diff_seconds(DateTime.utc_now(), offline_since) / 60 do
      min when min >= @drive_timeout_min ->
        timeout_drive(drive, data)

        {:next_state, {:driving, {:offline, last}, nil}, %{data | last_used: DateTime.utc_now()},
         [broadcast_summary(), schedule_fetch(30, data)]}

      _min ->
        {:keep_state, %{data | last_used: DateTime.utc_now()}, schedule_fetch(30, data)}
    end
  end

  def handle_event(
        :internal,
        {:update, {:online, now}},
        {:driving, {:offline, last}, drv},
        %Data{} = data
      ) do
    offline_start = parse_timestamp(last.drive_state.timestamp)
    offline_end = parse_timestamp(now.drive_state.timestamp)

    offline_min = DateTime.diff(offline_end, offline_start, :second) / 60

    has_gained_range? =
      nil not in [now.charge_state.ideal_battery_range, last.charge_state.ideal_battery_range] and
        now.charge_state.ideal_battery_range - last.charge_state.ideal_battery_range > 5

    Logger.info("Vehicle came back online after #{round(offline_min)} min", car_id: data.car.id)

    cond do
      has_gained_range? and offline_min >= 5 ->
        unless is_nil(drv), do: timeout_drive(drv, data)

        {:ok, %Log.ChargingProcess{charge_energy_added: added}} =
          Repo.transaction(fn ->
            {:ok, cproc} =
              call(data.deps.log, :start_charging_process, [
                data.car,
                create_position(last, data),
                [lookup_address: !data.import?]
              ])

            :ok = insert_charge(cproc, put_charge_defaults(last), data)
            :ok = insert_charge(cproc, put_charge_defaults(now), data)
            {:ok, cproc} = call(data.deps.log, :complete_charging_process, [cproc])

            cproc
          end)

        Logger.info("Vehicle was charged while being offline: #{added} kWh", car_id: data.car.id)

        {:next_state, :start, %{data | last_used: DateTime.utc_now()},
         {:next_event, :internal, {:update, {:online, now}}}}

      not has_gained_range? and offline_min >= @drive_timeout_min ->
        unless is_nil(drv), do: timeout_drive(drv, data)

        {:next_state, :start, %{data | last_used: DateTime.utc_now()},
         {:next_event, :internal, {:update, {:online, now}}}}

      not is_nil(drv) ->
        data = maybe_reconnect_stream(data)

        {:next_state, {:driving, :available, drv}, %{data | last_used: DateTime.utc_now()},
         {:next_event, :internal, {:update, {:online, now}}}}
    end
  end

  #### msg: asleep

  def handle_event(:internal, {:update, {:asleep, _vehicle}}, {:driving, _, drv}, data) do
    unless is_nil(drv), do: timeout_drive(drv, data)
    {:next_state, :start, data, schedule_fetch(data)}
  end

  #### msg: :online

  def handle_event(
        :internal,
        {:update, {:online, _} = e},
        {:driving, {:unavailable, _}, drv},
        %Data{} = data
      ) do
    Logger.info("Vehicle is back online", car_id: data.car.id)

    data = maybe_reconnect_stream(data)

    {:next_state, {:driving, :available, drv}, %{data | last_used: DateTime.utc_now()},
     {:next_event, :internal, {:update, e}}}
  end

  def handle_event(
        :internal,
        {:update, {:online, vehicle}},
        {:driving, :available, drv},
        %Data{} = data
      ) do
    interval = if streaming?(data), do: default_interval(), else: driving_interval()

    case vehicle do
      %Vehicle{drive_state: %Drive{shift_state: shift_state}} when shift_state in ~w(D N R) ->
        geofence =
          Repo.checkout(fn ->
            {:ok, pos} =
              call(data.deps.log, :insert_position, [drv, create_position(vehicle, data)])

            call(data.deps.locations, :find_geofence, [Map.put(pos, :car_id, data.car.id)])
          end)

        {:keep_state, %{data | last_used: DateTime.utc_now(), geofence: geofence},
         [broadcast_summary(), schedule_collection(interval, data)]}

      %Vehicle{drive_state: %Drive{shift_state: shift_state}} when shift_state in [nil, "P"] ->
        {:ok, {%Log.Drive{distance: km, duration_min: min}, geofence}} =
          Repo.transaction(fn ->
            {:ok, pos} =
              call(data.deps.log, :insert_position, [drv, create_position(vehicle, data)])

            geofence =
              call(data.deps.locations, :find_geofence, [Map.put(pos, :car_id, data.car.id)])

            {:ok, drive} =
              call(data.deps.log, :close_drive, [drv, [lookup_address: !data.import?]])

            {drive, geofence}
          end)

        Logger.info("Driving / Ended / #{km && round(km)} km – #{min} min", car_id: data.car.id)

        {:next_state, :start, %{data | last_used: DateTime.utc_now(), geofence: geofence},
         {:next_event, :internal, {:update, {:online, vehicle}}}}

      %Vehicle{drive_state: nil} ->
        Logger.warning("drive_state is nil!", car_id: data.car.id)
        {:keep_state_and_data, schedule_collection(interval, data)}
    end
  end

  #### :updating

  def handle_event(:internal, {:update, {:offline, _}}, {:updating, _update_id}, %Data{} = data) do
    Logger.warning("Vehicle went offline while updating", car_id: data.car.id)
    {:keep_state, %{data | last_used: DateTime.utc_now()}, schedule_fetch(data)}
  end

  def handle_event(:internal, {:update, {:online, vehicle}}, {:updating, update}, data) do
    alias VehicleState.SoftwareUpdate, as: SW

    case vehicle.vehicle_state do
      nil ->
        Logger.warning("Update / empty vehicle_state", car_id: data.car.id)
        {:keep_state, %{data | last_used: DateTime.utc_now()}, schedule_fetch(5, data)}

      %VehicleState{software_update: nil} ->
        Logger.warning("Update / empty payload",
          car_id: data.car.id
        )

        {:keep_state, %{data | last_used: DateTime.utc_now()}, schedule_fetch(5, data)}

      %VehicleState{software_update: %SW{status: "installing"}} ->
        {:keep_state, %{data | last_used: DateTime.utc_now()},
         schedule_fetch(default_interval(), data)}

      %VehicleState{software_update: %SW{status: "available"} = update} ->
        {:ok, %Log.Update{}} = call(data.deps.log, :cancel_update, [update])

        Logger.warning("Update canceled:\n\n#{inspect(update, pretty: true)}",
          car_id: data.car.id
        )

        {:next_state, :start, %{data | last_used: DateTime.utc_now()},
         {:next_event, :internal, {:update, {:online, vehicle}}}}

      %VehicleState{timestamp: ts, car_version: vsn, software_update: %SW{} = software_update} ->
        if software_update.status != "" and
             not (software_update.status == "downloading" and software_update.install_perc == 100) do
          Logger.error(
            """
            Unexpected update status: #{software_update.status}

            #{inspect(software_update, pretty: true)}
            """,
            car_id: data.car.id
          )
        end

        {:ok, %Log.Update{}} =
          call(data.deps.log, :finish_update, [update, vsn, [date: parse_timestamp(ts)]])

        Logger.info("Update / Installed #{vsn}", car_id: data.car.id)

        {:next_state, :start, %{data | last_used: DateTime.utc_now()},
         {:next_event, :internal, {:update, {:online, vehicle}}}}
    end
  end

  #### :asleep / :offline

  def handle_event(:internal, {:update, {:offline, _}} = event, {:offline, :pending}, data),
    do: confirm_status(data, event)

  def handle_event(:internal, {:update, {state, _}}, {state, interval}, data)
      when state in [:asleep, :offline] do
    limit = asleep_interval()

    if interval >= limit do
      {:keep_state_and_data, [schedule_fetch(limit, data), broadcast_summary()]}
    else
      {:next_state, {state, min(interval * 2, limit)}, data, schedule_fetch(interval, data)}
    end
  end

  def handle_event(:internal, {:update, {state, _}} = update, {prior, _interval}, data)
      when state in [:offline, :asleep] and prior in [:offline, :asleep] do
    # Keep the historical import event sequence unchanged.
    confirm_status(data, update)
  end

  def handle_event(:internal, {:update, {:online, _}} = event, {state, _interval}, %Data{} = data)
      when state in [:asleep, :offline] do
    {:next_state, :start, %{data | last_used: DateTime.utc_now()},
     {:next_event, :internal, event}}
  end

  # Private

  defp confirm_status(%Data{import?: true} = data, _),
    do: {:next_state, :start, data, schedule_fetch(data)}

  defp confirm_status(data, event),
    do: {:next_state, :start, data, {:next_event, :internal, event}}

  defp restore_last_known_values(%Vehicle{} = vehicle, data) do
    with %{drive_state: nil, charge_state: nil, climate_state: nil} <- vehicle,
         %Log.Position{} = position <- call(data.deps.log, :get_latest_position, [data.car]) do
      drive = %Drive{
        latitude: position.latitude,
        longitude: position.longitude,
        shift_state: :unknown
      }

      to_miles = fn km ->
        with km when not is_nil(km) <- km do
          km |> Convert.km_to_miles(2) |> Decimal.to_float()
        end
      end

      charge = %Charge{
        ideal_battery_range: to_miles.(position.ideal_battery_range_km),
        est_battery_range: to_miles.(position.est_battery_range_km),
        battery_range: to_miles.(position.rated_battery_range_km),
        battery_level: position.battery_level,
        usable_battery_level: position.usable_battery_level,
        charge_energy_added: :unknown,
        charger_actual_current: :unknown,
        charger_phases: :unknown,
        charger_power: :unknown,
        charger_voltage: :unknown,
        charge_port_door_open: :unknown,
        scheduled_charging_start_time: :unknown,
        time_to_full_charge: :unknown
      }

      climate = %Climate{
        outside_temp: position.outside_temp,
        inside_temp: position.inside_temp
      }

      vehicle_state = %VehicleState{
        odometer: position.odometer |> Convert.km_to_miles(6),
        car_version:
          case call(data.deps.log, :get_latest_update, [data.car]) do
            %Log.Update{version: version} -> version
            _ -> nil
          end
      }

      vehicle = %{
        vehicle
        | drive_state: drive,
          charge_state: charge,
          climate_state: climate,
          vehicle_state: vehicle_state
      }

      geofence =
        call(data.deps.locations, :find_geofence, [Map.put(position, :car_id, data.car.id)])

      {vehicle, geofence}
    else
      _ -> {vehicle, nil}
    end
  end

  defp retry_pending?(%Data{retry_at: at}),
    do: is_integer(at) and at > System.monotonic_time(:millisecond)

  defp backoff(data, seconds) do
    retry_at = System.monotonic_time(:millisecond) + fetch_timeout(seconds, :seconds)
    %{reset_probe(data) | retry_at: retry_at}
  end

  defp pause_online(from, car, %Data{} = data) do
    with {:ok, vehicle} <- pause_snapshot(data),
         :ok <- can_fall_asleep(vehicle, data) do
      Logger.info("Suspending logging [Triggered manually]", car_id: car.id)

      {:ok, _pos} = call(data.deps.log, :insert_position, [car, create_position(vehicle, data)])

      suspend_min =
        case {data.car.settings, streaming?(data)} do
          {%CarSettings{use_streaming_api: true}, true} -> 30
          {%CarSettings{suspend_min: s}, _} -> s
        end

      {:next_state, {:suspended, :online},
       %Data{data | last_state_change: DateTime.utc_now(), last_response: vehicle, task: nil},
       [
         {:reply, from, :ok},
         broadcast_fetch(false),
         broadcast_summary(),
         schedule_fetch(suspend_min, :minutes, data)
       ]}
    else
      {:resting, state, vehicle} ->
        {:next_state, :start, reset_probe(data),
         [{:reply, from, :ok}, {:next_event, :internal, {:update, {state, vehicle}}}]}

      {:error, {:too_many_request, seconds} = reason} ->
        {:keep_state, backoff(data, seconds),
         [{:reply, from, {:error, reason}}, schedule_fetch(seconds, data)]}

      {:error, reason} ->
        {:keep_state_and_data, {:reply, from, {:error, reason}}}
    end
  end

  defp reset_probe(%Data{} = data, outcome \\ :interrupted) do
    if match?([%{outcome: :checking} | _], data.wake_log), do: Activity.probe(data, outcome)

    %{
      data
      | online_since: nil,
        pre_online_check: :idle,
        confirmed_by: nil,
        wake_log: WakeLog.finish(data.wake_log, outcome)
    }
  end

  # A cached location older than the last sample is not evidence of activity.
  # Only active trips need a driving-speed retry. A parked car starts a new
  # status-only window before another vehicle_data request.
  defp retry_stale(:online, data) do
    data = reset_probe(%{data | last_state_change: DateTime.utc_now()})

    {:next_state, {:suspended, :online}, data,
     [broadcast_fetch(false), broadcast_summary(), schedule_fetch(asleep_interval(), data)]}
  end

  defp retry_stale({state, _}, data) when state in [:asleep, :offline, :suspended] do
    {:keep_state, reset_probe(data),
     [broadcast_fetch(false), broadcast_summary(), schedule_fetch(asleep_interval(), data)]}
  end

  defp retry_stale(state, data) do
    interval =
      if match?({:driving, _, _}, state), do: driving_interval(), else: default_interval()

    {:keep_state, data, [broadcast_fetch(false), schedule_fetch(interval, data)]}
  end

  defp observe_online(:start, vehicle, data) do
    {last, fence} =
      if is_nil(data.last_response),
        do: restore_last_known_values(vehicle, data),
        else: {data.last_response, data.geofence}

    # This is only a provisional state. Persist the first confirmed offline
    # response just like an initial asleep response.
    state = {:offline, :pending}

    {:keep_state, updated, actions} =
      observe_online(state, vehicle, %{data | last_response: last, geofence: fence})

    {:next_state, state, updated, actions}
  end

  defp observe_online(:online, vehicle, data) do
    # A parked car may be going to sleep during a detail read. Even if
    # the list API still says "online", return to status-only checks.
    state = {:suspended, :online}
    {:keep_state, updated, actions} = observe_online(state, vehicle, data)
    {:next_state, state, %{updated | last_state_change: DateTime.utc_now()}, actions}
  end

  defp observe_online({state, _}, _vehicle, data) when state in [:asleep, :offline, :suspended] do
    now = System.monotonic_time(:millisecond)

    data =
      cond do
        state == :suspended and streaming?(data) ->
          data

        data.car.settings.use_streaming_api and not streaming?(data) ->
          check = if data.pre_online_check == :idle, do: :probing, else: data.pre_online_check
          %{data | stream_pid: try_stream(data), pre_online_check: check}

        true ->
          data
      end

    # Check the complete confirmation window only on a new online status.
    # Never promote just because a timer fired or a stream stopped reporting.
    if not match?([%{outcome: :checking} | _], data.wake_log), do: Activity.probe(data, :start)
    data = %{data | wake_log: WakeLog.observe(data.wake_log)}
    window = wake_confirmation_seconds(data.car.settings)

    confirmation =
      cond do
        state == :suspended and streaming?(data) ->
          nil

        data.pre_online_check == :confirmed_fake ->
          nil

        data.pre_online_check == :confirmed_real ->
          data.confirmed_by || :stream

        data.car.fleet_api and TeslaMate.TeslaFleet.Readings.active?(data.car.id) ->
          :telemetry

        window == 0 ->
          :immediate

        now - (data.online_since || now) >= window * 1000 ->
          :window

        true ->
          nil
      end

    if confirmation do
      {:keep_state, %{data | pre_online_check: :confirmed_real, confirmed_by: confirmation},
       [broadcast_fetch(false), schedule_fetch(0, data)]}
    else
      actions = [broadcast_fetch(false), schedule_fetch(asleep_interval(), data)]
      actions = if is_nil(data.online_since), do: [broadcast_summary() | actions], else: actions
      {:keep_state, %{data | online_since: data.online_since || now}, actions}
    end
  end

  defp observe_online({:driving, _, _}, _vehicle, data) do
    {:keep_state, data, [broadcast_fetch(false), schedule_fetch(driving_interval(), data)]}
  end

  defp observe_online(_state, _vehicle, data) do
    Logger.warning("Discarded incomplete fetch result", car_id: data.car.id)
    {:keep_state, data, [broadcast_fetch(false), schedule_fetch(data)]}
  end

  defp fetch(%Data{car: car, deps: deps} = data, expected_state: state) do
    cond do
      data.status_only? or (not data.import? and match?({:driving, {_, _}, _}, state)) ->
        # An ongoing trip may resume after losing mobile reception. Only
        # request the next snapshot after the lightweight API confirms it.
        with {:ok, %Vehicle{state: "online", drive_state: nil} = vehicle} <-
               call(deps.api, :get_vehicle, [car.eid]) do
          if match?({:driving, _, _}, state) or match?({:charging, _}, state),
            do: call(deps.api, :get_vehicle_with_state, [car.eid]),
            else: {:ok, vehicle}
        end

      state == :online or match?({:driving, _, _}, state) or
        match?({:updating, _}, state) or match?({:charging, _}, state) or
          data.pre_online_check == :confirmed_real ->
        fetch_with_reachable_assumption(car.eid, deps)

      car.settings.use_streaming_api ->
        call(deps.api, :get_vehicle, [car.eid])

      true ->
        # Preserve the paired status/detail contract for offline imports
        # and snapshot providers. Live Api.get_vehicle/1 is status-only.
        with {:ok, %Vehicle{state: "online"} = vehicle} <- call(deps.api, :get_vehicle, [car.eid]) do
          if data.import? or
               match?(
                 %Vehicle{
                   drive_state: %Drive{},
                   charge_state: %Charge{},
                   climate_state: %Climate{},
                   vehicle_state: %VehicleState{},
                   vehicle_config: %VehicleConfig{}
                 },
                 vehicle
               ),
             do: call(deps.api, :get_vehicle_with_state, [car.eid]),
             else: {:ok, vehicle}
        end
    end
  end

  defp fetch_with_reachable_assumption(id, deps) do
    with {:error, :vehicle_unavailable} <- call(deps.api, :get_vehicle_with_state, [id]) do
      call(deps.api, :get_vehicle, [id])
    end
  end

  # A manual sleep request must never fetch vehicle_data. Check the light
  # endpoint for a transition to sleep. If it still reports online, use a
  # recent, complete snapshot for the parking and safety checks. Snapshot
  # providers may already include the full response. Api strips those fields
  # from all network status responses.
  defp pause_snapshot(%Data{car: car, deps: deps, last_response: last}) do
    case call(deps.api, :get_vehicle, [car.eid]) do
      {:ok, %Vehicle{state: "asleep"} = v} ->
        {:resting, :asleep, v}

      {:ok, %Vehicle{state: "offline"} = v} ->
        {:resting, :offline, v}

      {:ok, %Vehicle{state: "online", drive_state: %Drive{}} = v} ->
        recent_snapshot(v)

      {:ok, %Vehicle{state: "online", id: id, vin: vin}}
      when (is_binary(vin) and vin == car.vin) or
             (is_nil(vin) and is_integer(id) and id == car.eid) ->
        recent_snapshot(last)

      {:ok, %Vehicle{}} ->
        {:error, :gateway_error}

      {:error, :too_many_request, retry_after} ->
        {:error, {:too_many_request, retry_after}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp recent_snapshot(
         %Vehicle{
           drive_state: %Drive{timestamp: time},
           charge_state: %Charge{},
           climate_state: %Climate{},
           vehicle_state: %VehicleState{}
         } = vehicle
       )
       when is_integer(time) do
    if (System.system_time(:millisecond) - time) in -5_000..60_000,
      do: {:ok, vehicle},
      else: {:error, :busy}
  end

  defp recent_snapshot(_), do: {:error, :gateway_error}

  @terrain (case Mix.env() do
              :test -> TerrainMock
              _ -> Terrain
            end)

  defp create_position(%Vehicle{} = vehicle, %Data{car: car}) do
    position = %{
      date: parse_timestamp(vehicle.drive_state.timestamp),
      latitude: vehicle.drive_state.latitude,
      longitude: vehicle.drive_state.longitude,
      speed: Convert.mph_to_kmh(vehicle.drive_state.speed),
      power: vehicle.drive_state.power,
      battery_level: vehicle.charge_state.battery_level,
      usable_battery_level: vehicle.charge_state.usable_battery_level,
      outside_temp: vehicle.climate_state.outside_temp,
      inside_temp: vehicle.climate_state.inside_temp,
      odometer: Convert.miles_to_km(vehicle.vehicle_state.odometer, 6),
      ideal_battery_range_km: Convert.miles_to_km(vehicle.charge_state.ideal_battery_range, 2),
      est_battery_range_km: Convert.miles_to_km(vehicle.charge_state.est_battery_range, 2),
      rated_battery_range_km: Convert.miles_to_km(vehicle.charge_state.battery_range, 2),
      fan_status: vehicle.climate_state.fan_status,
      is_climate_on: vehicle.climate_state.is_climate_on,
      driver_temp_setting: vehicle.climate_state.driver_temp_setting,
      passenger_temp_setting: vehicle.climate_state.passenger_temp_setting,
      is_rear_defroster_on: vehicle.climate_state.is_rear_defroster_on,
      is_front_defroster_on: vehicle.climate_state.is_front_defroster_on,
      battery_heater_on: vehicle.charge_state.battery_heater_on,
      battery_heater: vehicle.climate_state.battery_heater,
      battery_heater_no_power: vehicle.climate_state.battery_heater_no_power,
      tpms_pressure_fl: vehicle.vehicle_state.tpms_pressure_fl,
      tpms_pressure_fr: vehicle.vehicle_state.tpms_pressure_fr,
      tpms_pressure_rl: vehicle.vehicle_state.tpms_pressure_rl,
      tpms_pressure_rr: vehicle.vehicle_state.tpms_pressure_rr
    }

    elevation =
      case car do
        %Car{settings: %CarSettings{use_streaming_api: true}} -> nil
        %Car{} -> @terrain.get_elevation({position.latitude, position.longitude})
      end

    Map.put(position, :elevation, elevation)
  end

  defp create_position(%Stream.Data{} = stream_data, %Data{}) do
    %{
      date: stream_data.time,
      latitude: stream_data.est_lat,
      longitude: stream_data.est_lng,
      power: stream_data.power,
      speed: Convert.mph_to_kmh(stream_data.speed),
      battery_level: stream_data.soc,
      elevation: stream_data.elevation,
      odometer: Convert.miles_to_km(stream_data.odometer, 6)
    }
  end

  defp insert_charge(charging_process, %Vehicle{} = vehicle, data) do
    attrs = %{
      date: parse_timestamp(vehicle.charge_state.timestamp),
      battery_heater_on: vehicle.charge_state.battery_heater_on,
      battery_heater: vehicle.climate_state.battery_heater,
      battery_heater_no_power: vehicle.climate_state.battery_heater_no_power,
      battery_level: vehicle.charge_state.battery_level,
      usable_battery_level: vehicle.charge_state.usable_battery_level,
      charge_energy_added: vehicle.charge_state.charge_energy_added,
      charger_actual_current: vehicle.charge_state.charger_actual_current,
      charger_phases: vehicle.charge_state.charger_phases,
      charger_pilot_current: vehicle.charge_state.charger_pilot_current,
      charger_power: vehicle.charge_state.charger_power || 0,
      charger_voltage: vehicle.charge_state.charger_voltage,
      conn_charge_cable: vehicle.charge_state.conn_charge_cable,
      fast_charger_present: vehicle.charge_state.fast_charger_present,
      fast_charger_brand: vehicle.charge_state.fast_charger_brand,
      fast_charger_type: vehicle.charge_state.fast_charger_type,
      ideal_battery_range_km: Convert.miles_to_km(vehicle.charge_state.ideal_battery_range, 2),
      rated_battery_range_km: Convert.miles_to_km(vehicle.charge_state.battery_range, 2),
      not_enough_power_to_heat: vehicle.charge_state.not_enough_power_to_heat,
      outside_temp: vehicle.climate_state.outside_temp
    }

    case call(data.deps.log, :insert_charge, [charging_process, attrs]) do
      {:error, %Ecto.Changeset{} = changeset} ->
        errors =
          Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
            Enum.reduce(opts, message, fn {key, value}, acc ->
              String.replace(acc, "%{#{key}}", to_string(value))
            end)
          end)

        Logger.warning("Invalid charge data: #{inspect(errors, pretty: true)}",
          car_id: data.car.id
        )

      {:ok, _charge} ->
        :ok
    end
  end

  defp try_to_suspend(vehicle, current_state, %Data{car: car} = data) do
    {suspend_after_idle_min, suspend_min, i} =
      case {car.settings, streaming?(data)} do
        {%CarSettings{use_streaming_api: true}, true} -> {3, 30, 2}
        {%CarSettings{suspend_after_idle_min: i, suspend_min: s}, _} -> {i, s, 1}
      end

    suspend? = diff_seconds(DateTime.utc_now(), data.last_used) / 60 >= suspend_after_idle_min
    service_mode? = service_mode?(vehicle)

    if suspend? and not service_mode? and unlocked?(vehicle) and
         not car.settings.req_not_unlocked do
      Logger.debug("Unlocked ...", car_id: car.id)
    end

    case can_fall_asleep(vehicle, data) do
      {:error, :sentry_mode} ->
        {:keep_state, %Data{data | last_used: DateTime.utc_now()},
         [broadcast_summary(), schedule_collection(30 * i, data)]}

      {:error, :preconditioning} ->
        if suspend?, do: Logger.warning("Preconditioning ...", car_id: car.id)

        {:keep_state, %Data{data | last_used: DateTime.utc_now()},
         [broadcast_summary(), schedule_collection(30 * i, data)]}

      {:error, :dogmode} ->
        if suspend?, do: Logger.warning("Dog Mode is enabled ...", car_id: car.id)

        {:keep_state, %Data{data | last_used: DateTime.utc_now()},
         [broadcast_summary(), schedule_collection(30 * i, data)]}

      {:error, :user_present} ->
        if suspend?, do: Logger.warning("User present ...", car_id: car.id)

        {:keep_state, %Data{data | last_used: DateTime.utc_now()},
         [broadcast_summary(), schedule_collection(default_interval(), data)]}

      {:error, :downloading_update} ->
        if suspend?, do: Logger.warning("Downloading update ...", car_id: car.id)

        {:keep_state, %Data{data | last_used: DateTime.utc_now()},
         [broadcast_summary(), schedule_collection(default_interval() * i, data)]}

      {:error, :doors_open} ->
        if suspend?, do: Logger.warning("Doors open ...", car_id: car.id)

        {:keep_state, %Data{data | last_used: DateTime.utc_now()},
         [broadcast_summary(), schedule_collection(default_interval() * i, data)]}

      {:error, :trunk_open} ->
        if suspend?, do: Logger.warning("Trunk open ...", car_id: car.id)

        {:keep_state, %Data{data | last_used: DateTime.utc_now()},
         [broadcast_summary(), schedule_collection(default_interval() * i, data)]}

      {:error, :power_usage} ->
        if suspend?, do: Logger.warning("Power usage ...", car_id: car.id)

        {:keep_state, %Data{data | last_used: DateTime.utc_now()},
         [broadcast_summary(), schedule_collection(default_interval() * i, data)]}

      {:error, :unlocked} ->
        if suspend? and not service_mode?, do: Logger.warning("Unlocked ...", car_id: car.id)

        {:keep_state_and_data,
         [broadcast_summary(), schedule_collection(default_interval() * i, data)]}

      :ok ->
        if suspend? do
          {:ok, _pos} =
            call(data.deps.log, :insert_position, [car, create_position(vehicle, data)])

          events = [broadcast_summary(), schedule_fetch(suspend_min, :minutes, data)]

          case current_state do
            {:suspended, _} ->
              {:keep_state_and_data, events}

            _ ->
              Logger.info("Suspending logging", car_id: car.id)

              {:next_state, {:suspended, current_state},
               %Data{data | last_state_change: DateTime.utc_now()}, events}
          end
        else
          # A fast drive/charge sampling preference must not keep a parked
          # vehicle awake. Longer configured intervals are still respected.
          idle_interval = max(default_interval() * i, car.settings.polling_interval || 0)
          {:keep_state_and_data, [broadcast_summary(), schedule_fetch(idle_interval, data)]}
        end
    end
  end

  defp can_fall_asleep(vehicle, %Data{car: car}) do
    case {vehicle, car.settings} do
      {%Vehicle{vehicle_state: %VehicleState{is_user_present: true}}, _} ->
        {:error, :user_present}

      {%Vehicle{climate_state: %Climate{is_preconditioning: true}}, _} ->
        {:error, :preconditioning}

      {%Vehicle{climate_state: %Climate{climate_keeper_mode: "dog"}}, _} ->
        {:error, :dogmode}

      {%Vehicle{vehicle_state: %VehicleState{sentry_mode: true}}, _} ->
        {:error, :sentry_mode}

      {%Vehicle{
         vehicle_state: %VehicleState{
           software_update: %VehicleState.SoftwareUpdate{
             status: "downloading",
             download_perc: download_percentage
           }
         }
       }, _}
      when download_percentage < 100 ->
        {:error, :downloading_update}

      {%Vehicle{vehicle_state: %VehicleState{df: df, pf: pf, dr: dr, pr: pr}}, _}
      when is_number(df) and is_number(pf) and is_number(dr) and is_number(pr) and
             (df > 0 or pf > 0 or dr > 0 or pr > 0) ->
        {:error, :doors_open}

      {%Vehicle{vehicle_state: %VehicleState{ft: ft, rt: rt}}, _}
      when is_number(ft) and is_number(rt) and (ft > 0 or rt > 0) ->
        {:error, :trunk_open}

      {%Vehicle{vehicle_state: %VehicleState{locked: false}},
       %CarSettings{req_not_unlocked: true}} ->
        {:error, :unlocked}

      {%Vehicle{drive_state: %Drive{power: power}}, _}
      when is_number(power) and power > 0 ->
        {:error, :power_usage}

      {%Vehicle{}, %CarSettings{}} ->
        :ok
    end
  end

  defp service_mode?(%Vehicle{vehicle_state: %VehicleState{service_mode: true}}), do: true
  defp service_mode?(_vehicle), do: false

  defp unlocked?(%Vehicle{vehicle_state: %VehicleState{locked: false}}), do: true
  defp unlocked?(_vehicle), do: false

  defp log_service_mode_transition(prev, current, car_id) do
    case {service_mode?(prev), service_mode?(current)} do
      {false, true} ->
        Logger.info("Car entered service mode", car_id: car_id)

      {true, false} ->
        Logger.info("Car left service mode", car_id: car_id)

      _ ->
        :ok
    end
  end

  defp start_drive(position, %Data{car: car, deps: deps} = data) do
    Logger.info("Driving / Start", car_id: car.id)

    {:ok, {drive, geofence}} =
      Repo.transaction(fn ->
        {:ok, drive} = call(deps.log, :start_drive, [car])
        {:ok, pos} = call(deps.log, :insert_position, [drive, position])
        geofence = call(deps.locations, :find_geofence, [Map.put(pos, :car_id, car.id)])
        {drive, geofence}
      end)

    now = DateTime.utc_now()
    data = %Data{data | last_state_change: now, last_used: now, geofence: geofence}

    {drive, data}
  end

  defp timeout_drive(drive, %Data{} = data) do
    {:ok, %Log.Drive{distance: km, duration_min: min}} =
      call(data.deps.log, :close_drive, [drive, [lookup_address: !data.import?]])

    Logger.info("Driving / Timeout / #{km && round(km)} km – #{min} min", car_id: data.car.id)
  end

  defp merge(
         %Vehicle{drive_state: %Drive{}, charge_state: %Charge{}, vehicle_state: %VehicleState{}} =
           vehicle,
         %Stream.Data{} = stream_data,
         opts \\ []
       ) do
    timestamp =
      if Keyword.get(opts, :time, false) do
        DateTime.to_unix(stream_data.time, :millisecond)
      else
        vehicle.drive_state.timestamp
      end

    %Vehicle{
      vehicle
      | drive_state: %{
          vehicle.drive_state
          | timestamp: timestamp,
            latitude: stream_data.est_lat,
            longitude: stream_data.est_lng,
            speed: stream_data.speed,
            power: stream_data.power,
            heading: stream_data.est_heading,
            shift_state: stream_data.shift_state
        },
        charge_state: %{
          vehicle.charge_state
          | battery_level: stream_data.soc
        },
        vehicle_state: %{
          vehicle.vehicle_state
          | odometer: stream_data.odometer
        }
    }
  end

  defp put_charge_defaults(vehicle) do
    charge_state =
      vehicle.charge_state
      |> Map.update!(:charge_energy_added, fn
        nil -> 0
        val -> val
      end)
      |> Map.update!(:charger_power, fn
        nil -> 0
        val -> val
      end)

    Map.put(vehicle, :charge_state, charge_state)
  end

  defp synchronize_updates(%Vehicle{vehicle_state: vehicle_state}, %Data{car: car} = data) do
    case vehicle_state do
      %VehicleState{timestamp: ts, car_version: vsn} when is_binary(vsn) ->
        case call(data.deps.log, :get_latest_update, [car]) do
          nil ->
            {:ok, _} =
              call(data.deps.log, :insert_missed_update, [car, vsn, [date: parse_timestamp(ts)]])

          %Log.Update{version: last_vsn} when is_binary(last_vsn) ->
            if normalize_version(last_vsn) < normalize_version(vsn) do
              Logger.info("Logged missing software update: #{vsn}", car_id: car.id)

              {:ok, _} =
                call(data.deps.log, :insert_missed_update, [car, vsn, [date: parse_timestamp(ts)]])
            end

          %Log.Update{version: nil} ->
            nil
        end

      _ ->
        Logger.warning("Unexpected software version",
          car_id: car.id
        )
    end
  end

  defp normalize_version(vsn) when is_binary(vsn) do
    vsn
    |> String.split(" ", parts: 2)
    |> hd()
    |> String.split(".")
    |> Enum.map(&String.pad_leading(&1, 4, "0"))
  end

  defp stale?(%Stream.Data{}, nil), do: false

  defp stale?(%Stream.Data{} = stream_data, %Vehicle{} = last_response) do
    last_response_time =
      case last_response do
        %Vehicle{drive_state: %Drive{timestamp: t}} when is_number(t) -> parse_timestamp(t)
        %Vehicle{drive_state: %Drive{timestamp: %DateTime{} = t}} -> t
        _ -> nil
      end

    last_response_time != nil and DateTime.compare(last_response_time, stream_data.time) == :gt
  end

  defp fresh_sample?(%Stream.Data{time: %DateTime{} = time}),
    do: DateTime.diff(DateTime.utc_now(), time) in -5..30

  defp fresh_sample?(_), do: false

  defp streaming?(%Data{stream_pid: pid}), do: is_pid(pid) and Process.alive?(pid)

  # Fleet has no legacy streaming credentials. Also handle old saved
  # preferences and transient stream errors without restarting this logger.
  defp try_stream(%Data{window: %ActivityWindow{}}), do: nil
  defp try_stream(%Data{car: %Car{fleet_api: true}}), do: nil

  defp try_stream(%Data{} = data) do
    case connect_stream(data) do
      {:ok, pid} -> pid
      _ -> nil
    end
  end

  defp connect_stream(%Data{car: car} = data) do
    Logger.info("Stream connecting ...", car_id: car.id)

    me = self()

    id =
      if System.get_env("TESLA_WSS_USE_VIN") do
        data.car.vin
      else
        data.car.vid
      end

    call(data.deps.api, :stream, [
      id,
      fn stream_data -> send(me, {:stream, stream_data}) end
    ])
  end

  defp disconnect_stream(%Data{stream_pid: nil}), do: :ok

  defp disconnect_stream(%Data{stream_pid: pid} = data) when is_pid(pid) do
    Logger.info("Stream disconnecting ...", car_id: data.car.id)
    Stream.disconnect(pid)
  end

  defp maybe_reconnect_stream(%Data{car: %Car{settings: settings}} = data) do
    case {settings, streaming?(data)} do
      {%CarSettings{use_streaming_api: true}, false} ->
        %Data{data | stream_pid: try_stream(data)}

      {%CarSettings{}, _} ->
        data
    end
  end

  defp summary_topic(car_id) when is_number(car_id), do: "#{__MODULE__}/summary/#{car_id}"
  defp fetch_topic(car_id) when is_number(car_id), do: "#{__MODULE__}/fetch/#{car_id}"

  defp determince_interval(n) when is_nil(n) or n <= 0, do: 5
  defp determince_interval(n), do: round(250 / n) |> min(20) |> max(charging_interval())

  defp fuse_name(:vehicle_not_found, car_id), do: :"#{__MODULE__}_#{car_id}_not_found"
  defp fuse_name(:api_error, car_id), do: :"#{__MODULE__}_#{car_id}_api_error"

  defp broadcast_summary, do: {:next_event, :internal, :broadcast_summary}
  defp broadcast_fetch(status), do: {:next_event, :internal, {:broadcast_fetch, status}}

  defp schedule_position_storing do
    {{:timeout, :store_position}, :timer.minutes(5), :store_position}
  end

  defp date_opts(%Vehicle{drive_state: %Drive{timestamp: nil}}), do: []
  defp date_opts(%Vehicle{drive_state: %Drive{timestamp: ts}}), do: [date: parse_timestamp(ts)]
  defp date_opts(%Vehicle{}), do: []

  defp parse_timestamp(ts), do: DateTime.from_unix!(ts, :millisecond)

  @impl true
  def terminate(reason, state, %Data{window: %ActivityWindow{}} = data)
      when reason in [:normal, :shutdown] do
    if data.task, do: Task.shutdown(data.task, :brutal_kill)

    if data.window.activity || state != :start do
      now = DateTime.utc_now()
      Log.finish_observation(data.car, now)
      Activity.record(data.car.id, "capture_end", "collector", now)

      case state do
        {:driving, _, %Log.Drive{} = drive} -> Log.close_drive(drive, lookup_address: false)
        {:charging, process} -> Log.complete_charging_process(process)
        _ -> :ok
      end
    end

    :ok
  end

  def terminate(_, _, _), do: :ok

  defp deadline_timer(window),
    do:
      {{:timeout, :fleet_deadline},
       max(0, DateTime.diff(window.deadline, DateTime.utc_now(), :millisecond)), :close_window}

  defp retry_activity(state, data, reason) do
    # Only one transient retry, with the original deadline and online check.
    # Never retry a resting car, a denied grant or a parked tail.
    if data.snapshot_retries == 0 and data.window.activity in [:drive, :charge] and
         ActivityWindow.open?(data.window, DateTime.add(DateTime.utc_now(), 5)) do
      {:keep_state, %{data | snapshot_retries: 1},
       [broadcast_fetch(false), {:state_timeout, 5_000, :fetch}]}
    else
      stop_activity(state, data, reason)
    end
  end

  defp stop_activity(state, data, reason) do
    if data.task, do: Task.shutdown(data.task, :brutal_kill)

    case state do
      {:driving, _, %Log.Drive{} = drv} -> timeout_drive(drv, data)
      {:charging, cproc} -> call(data.deps.log, :complete_charging_process, [cproc])
      _ -> :ok
    end

    if data.window.activity || state != :start do
      Log.finish_observation(data.car, DateTime.utc_now())

      label =
        case reason do
          :resting -> "capture_offline"
          :finished -> "capture_end"
          :auth -> "capture_auth"
          :scope -> "capture_scope"
          :rate_limited -> "capture_limited"
          :network -> "capture_network"
          :missing -> "capture_missing"
          :unavailable -> "capture_unavailable"
          _ -> "capture_blocked"
        end

      Activity.record(data.car.id, label, "collector")
    end

    delay =
      case reason do
        :rate_limited -> 300
        reason when reason in [:failed, :auth, :scope, :unavailable] -> 60
        reason when reason in [:network, :missing] -> 15
        _ -> 0
      end

    cleared = %{
      data
      | window: ActivityWindow.halt(data.window, delay),
        snapshot_retries: 0,
        task: nil,
        last_response: nil,
        last_state_change: DateTime.utc_now(),
        geofence: nil
    }

    {:next_state, :start, cleared,
     [
       {{:timeout, :fleet_deadline}, :cancel},
       {:state_timeout, :cancel},
       {{:timeout, :store_position}, :cancel},
       broadcast_fetch(false),
       broadcast_summary()
     ]}
  end

  defp schedule_collection(
         _default,
         %Data{window: %ActivityWindow{}, car: %{settings: settings}} = data
       ) do
    {:state_timeout, :timer.seconds(ActivityWindow.interval(settings, data.window.activity)),
     :fetch}
  end

  defp schedule_collection(default, %Data{car: %Car{settings: settings}} = data) do
    interval =
      case settings.polling_interval do
        value when is_integer(value) and value > 0 -> value
        _ -> default
      end

    schedule_fetch(interval, data)
  end

  defp schedule_fetch(%Data{} = data), do: schedule_fetch(10, :seconds, data)

  defp schedule_fetch(n, %Data{} = data),
    do: schedule_fetch(n |> max(minimum_interval()), :seconds, data)

  defp schedule_fetch(_n, _unit, %Data{import?: true}), do: {:state_timeout, 0, :fetch}
  defp schedule_fetch(n, unit, _), do: {:state_timeout, fetch_timeout(n, unit), :fetch}

  case(Mix.env()) do
    :test -> defp fetch_timeout(n, _), do: round(n)
    _ -> defp fetch_timeout(n, unit), do: round(apply(:timer, unit, [n]))
  end

  case(Mix.env()) do
    :test -> defp diff_seconds(a, b), do: DateTime.diff(a, b, :millisecond)
    _ -> defp diff_seconds(a, b), do: DateTime.diff(a, b, :second)
  end
end
