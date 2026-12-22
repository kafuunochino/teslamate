defmodule TeslaMate.Vehicles do
  use Supervisor

  require Logger

  alias __MODULE__.Vehicle
  alias TeslaMate.Settings.CarSettings
  alias TeslaMate.Log.Car
  alias TeslaMate.{Log, Repo}
  import Ecto.Query, only: [from: 2]

  @name __MODULE__

  def start_link(opts) do
    Supervisor.start_link(__MODULE__, opts, name: @name)
  end

  def list do
    Supervisor.which_children(@name)
    |> Enum.filter(fn {_, pid, _, _} -> is_pid(pid) end)
    |> Task.async_stream(fn {_, pid, _, _} -> summary(pid) end,
      ordered: false,
      max_concurrency: 10,
      timeout: 1_000,
      on_timeout: :kill_task
    )
    |> Enum.flat_map(fn
      {:ok, %Vehicle.Summary{} = summary} -> [summary]
      _ -> []
    end)
    |> Enum.sort_by(fn %Vehicle.Summary{car: %Car{id: id, display_priority: dp}} ->
      {dp, id}
    end)
  catch
    :exit, _ -> []
  end

  def ensure_started(%Car{} = car) do
    car |> reload_car() |> start_collector()
  end

  defp reload_car(car) do
    TeslaMate.Repo.get!(Car, car.id) |> TeslaMate.Repo.preload(:settings)
  end

  defp start_collector(%Car{account_archived_at: nil, settings: %{enabled: true}} = car) do
    case Supervisor.start_child(@name, {Vehicle, car: car}) do
      {:ok, _} -> :ok
      {:error, {:already_started, pid}} -> GenStateMachine.cast(pid, :authorized)
      {:error, :already_present} -> :ok
      _ -> {:error, :collector_start_failed}
    end
  end

  defp start_collector(_), do: :ok

  # The setting has already been committed. Read it again so concurrent
  # changes and archived vehicles cannot start a disabled collector.
  def sync_settings(%Car{id: id} = car) do
    if Process.whereis(@name) do
      case reload_car(car) do
        %Car{account_archived_at: nil, settings: %{enabled: true}} = current ->
          if start_collector(current) != :ok,
            do: Logger.warning("Cannot start vehicle collector", car_id: id)

        _ ->
          stop_collector(id)
      end
    end

    :ok
  catch
    :exit, _ -> :ok
  end

  def stop_archived(id) do
    if match?(%Car{account_archived_at: at} when not is_nil(at), TeslaMate.Repo.get(Car, id)) do
      stop_collector(id)
    end

    :ok
  catch
    :exit, _ -> :ok
  end

  defp stop_collector(id) do
    if pid = Process.whereis(@name) do
      child = :"#{Vehicle}_#{id}"
      Supervisor.terminate_child(pid, child)
      Supervisor.delete_child(pid, child)
    end
  end

  # A changed Owner API ID affects one car. Reconcile the stable VIN and
  # leave every other collector, open drive and sleep timer untouched.
  def rediscover(%Car{fleet_api: false, vin: vin} = car) when is_binary(vin) do
    with {:ok, vehicles} <- TeslaMate.Api.list_vehicles(),
         %TeslaApi.Vehicle{id: eid, vehicle_id: vid}
         when is_integer(eid) and eid > 0 and
                is_integer(vid) and vid > 0 and (eid != car.eid or vid != car.vid) <-
           Enum.find(vehicles, &(&1.vin == vin)) do
      Repo.transaction(fn ->
        current =
          Repo.one(
            from c in Car,
              where:
                c.id == ^car.id and c.vin == ^vin and
                  not c.fleet_api and is_nil(c.account_archived_at),
              lock: "FOR UPDATE"
          )

        if is_nil(current), do: Repo.rollback(:unavailable)
        current = Repo.preload(current, :settings)
        unless current.settings.enabled, do: Repo.rollback(:disabled)

        case Log.update_car(current, %{eid: eid, vid: vid}) do
          {:ok, updated} -> updated
          {:error, _} -> Repo.rollback(:conflict)
        end
      end)
    else
      {:error, :too_many_request, _} = limited -> limited
      _ -> {:error, :unavailable}
    end
  end

  def rediscover(_), do: {:error, :unavailable}

  def kill do
    Logger.warning("Restarting #{__MODULE__} supervisor")
    __MODULE__ |> Process.whereis() |> Process.exit(:kill)
  end

  def restart do
    with :ok <- Supervisor.stop(@name, :normal),
         :ok <- block_until_started(250) do
      :ok
    end
  end

  # Dashboards can fall back to the last stored position while a collector
  # is starting, stopping, or blocked on a manual command.
  def summary(id) do
    Vehicle.summary(id, 500)
  catch
    :exit, _ -> nil
  end

  def resume_logging(id), do: command(&Vehicle.resume_logging/1, id)
  def suspend_logging(id), do: command(&Vehicle.suspend_logging/1, id)

  defp command(request, id) do
    case request.(id) do
      :ok -> :ok
      {:error, reason} when is_atom(reason) -> {:error, reason}
      {:error, {:too_many_request, _}} -> {:error, :too_many_request}
      _ -> {:error, :collector_unavailable}
    end
  catch
    :exit, {:timeout, _} -> {:error, :timeout}
    :exit, _ -> {:error, :collector_unavailable}
  end

  defdelegate subscribe_to_summary(id), to: Vehicle
  defdelegate unsubscribe_from_summary(id), to: Vehicle
  defdelegate subscribe_to_fetch(id), to: Vehicle

  # Callbacks

  @impl true
  def init(opts) do
    children =
      opts
      |> Keyword.get_lazy(:vehicles, &list_vehicles!/0)
      |> Enum.flat_map(fn vehicle ->
        case create_or_update(vehicle) do
          {:ok, car} ->
            [{Keyword.get(opts, :vehicle, Vehicle), car: car}]

          {:error, _} ->
            Logger.warning("Skipping vehicle with missing or conflicting identifiers")
            []
        end
      end)
      |> Enum.uniq_by(fn {_mod, car: %Car{id: id}} -> id end)
      |> Enum.filter(fn {_mod, car: %Car{settings: settings, account_archived_at: at}} ->
        settings.enabled and is_nil(at)
      end)

    Supervisor.init(children,
      strategy: :one_for_one,
      max_restarts: 5,
      max_seconds: 60
    )
  end

  # Private

  defp block_until_started(0), do: {:error, :restart_failed}

  defp block_until_started(retries) when retries > 0 do
    with pid when is_pid(pid) <- Process.whereis(@name),
         true <- Process.alive?(pid) do
      :ok
    else
      _ ->
        Process.sleep(10)
        block_until_started(retries - 1)
    end
  end

  defp list_vehicles! do
    if CarSettings.passive_default?() or TeslaMate.Vehicles.ActivityWindow.configured?() do
      # In passive mode even a transient restart or a refreshed token must
      # not cause vehicle discovery. Manual per-car opt-ins survive restarts.
      saved =
        from(c in Car,
          join: s in assoc(c, :settings),
          where: s.enabled and is_nil(c.account_archived_at)
        )

      Repo.all(saved) |> Enum.map(&stored_vehicle/1)
    else
      discover_vehicles()
    end
  end

  defp stored_vehicle(car) do
    %TeslaApi.Vehicle{id: car.eid, vehicle_id: car.vid, vin: car.vin, display_name: car.name}
  end

  defp discover_vehicles do
    case TeslaMate.Api.list_vehicles() do
      {:error, :not_signed_in} ->
        fallback_vehicles()

      {:error, :too_many_request, retry_after} ->
        Logger.warning("Could not get vehicles: rate limited, retry after #{retry_after}s")
        fallback_vehicles()

      {:error, reason} ->
        Logger.warning("Could not get vehicles: #{inspect(TeslaApi.Error.category(reason))}")
        fallback_vehicles()

      {:ok, []} ->
        fallback_vehicles()

      {:ok, vehicles} ->
        (vehicles ++ fleet_vehicles()) |> Enum.uniq_by(& &1.vin)
    end
  end

  defp fleet_vehicles do
    Log.list_cars()
    |> Enum.filter(& &1.fleet_api)
    |> Enum.map(fn car ->
      %TeslaApi.Vehicle{id: car.eid, vehicle_id: car.vid, vin: car.vin, display_name: car.name}
    end)
  end

  defp fallback_vehicles do
    vehicles =
      Log.list_cars()
      |> Enum.map(fn %Car{eid: eid, vid: vid, vin: vin, name: name} ->
        %TeslaApi.Vehicle{id: eid, vin: vin, vehicle_id: vid, display_name: name}
      end)

    if vehicles != [] do
      Logger.warning("Using #{length(vehicles)} saved vehicle(s) for discovery")
    end

    vehicles
  end

  def create_or_update!(%TeslaApi.Vehicle{} = vehicle) do
    {:ok, car} = create_or_update(vehicle)
    car
  end

  defp create_or_update(%TeslaApi.Vehicle{vin: vin} = vehicle)
       when is_binary(vin) and vin != "" do
    car =
      Log.get_car_by(vin: vin) || Log.get_car_by(vid: vehicle.vehicle_id) ||
        Log.get_car_by(eid: vehicle.id) || new_car(vehicle)

    # Older releases used a placeholder VIN for existing history. Those
    # cars can still be matched by VID/EID. Never replace another real VIN.
    if car.vin in [nil, vin] or car.vin == "__legacy_null_vin__:#{car.id}" do
      name =
        case vehicle.display_name do
          value when is_binary(value) and value != "" -> value
          _ -> car.name
        end

      car
      |> Car.changeset(%{
        name: name,
        eid: vehicle.id || car.eid,
        vid: vehicle.vehicle_id || car.vid,
        vin: vin
      })
      |> Log.create_or_update_car()
    else
      {:error, :vehicle_mismatch}
    end
  end

  defp create_or_update(_), do: {:error, :missing_vin}

  defp new_car(vehicle) do
    settings =
      case Vehicle.identify(vehicle) do
        {:ok, %{model: m, trim_badging: trim_badging, marketing_name: marketing_name}}
        when m in ["S", "X"] and (trim_badging == nil or is_binary(marketing_name)) ->
          %CarSettings{suspend_min: 12}

        {:ok, %{model: m}} when m in ["3", "Y"] ->
          %CarSettings{suspend_min: 12}

        _ ->
          %CarSettings{}
      end

    %Car{settings: %{settings | enabled: not CarSettings.passive_default?()}}
  end
end
