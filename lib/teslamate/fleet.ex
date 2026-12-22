defmodule TeslaMate.Fleet do
  @moduledoc """
  Read-only, authorization-aware queries for the unified web platform.

  Every public function accepts the current platform user and resolves a car
  through `TeslaMate.Accounts` before querying telemetry. This is the primary
  defence against cross-tenant IDOR vulnerabilities.
  """

  import Ecto.Query, warn: false

  alias TeslaMate.Accounts
  alias TeslaMate.Accounts.User
  alias TeslaMate.Locations.{Address, GeoFence}
  alias TeslaMate.Log.{Car, Charge, ChargingProcess, Drive, Position, State, Update}
  alias TeslaMate.Repo
  alias TeslaMate.{SleepProfile, SleepRange}
  alias TeslaMate.TeslaFleet.{SignalTrends, CloudStatus, Motion, Observations}
  alias TeslaMate.UsageAnalysis
  alias TeslaMate.Vehicles

  @allowed_ranges [7, 30, 90, 365]
  @page_size 20

  # Telemetry timestamps are stored as UTC without a PostgreSQL time zone.
  defmacrop beijing_timestamp(field) do
    quote do
      fragment("(? AT TIME ZONE 'UTC' AT TIME ZONE 'Asia/Shanghai')", unquote(field))
    end
  end

  @doc "One indexed lookup per relation and car, with no history aggregates."
  def vehicles(%User{} = user) do
    cars = Accounts.list_accessible_cars(user) |> Repo.preload(:settings)
    ids = Enum.map(cars, & &1.id)

    position =
      from p in Position,
        where: p.car_id == parent_as(:car).id,
        order_by: [desc: p.date, desc: p.id],
        limit: 1

    state =
      from s in State,
        where: s.car_id == parent_as(:car).id,
        order_by: [desc: s.start_date, desc: s.id],
        limit: 1

    update =
      from u in Update,
        where: u.car_id == parent_as(:car).id,
        order_by: [desc: u.start_date, desc: u.id],
        limit: 1

    snapshots =
      Repo.all(
        from c in Car,
          as: :car,
          where: c.id in ^ids,
          left_lateral_join: p in subquery(position),
          on: true,
          left_lateral_join: s in subquery(state),
          on: true,
          left_lateral_join: u in subquery(update),
          on: true,
          select: {c.id, p, s, u}
      )

    # A blocked collector cannot hold up each other vehicle in sequence.
    # Cards never display a private fence, so omit it from the LiveView data.
    live =
      ids
      |> Task.async_stream(fn id -> {id, Vehicles.summary(id)} end,
        max_concurrency: 10,
        timeout: 1_000,
        on_timeout: :kill_task,
        ordered: false
      )
      |> Enum.reduce(%{}, fn
        {:ok, {id, %{} = summary}}, reports ->
          Map.put(reports, id, Map.put(summary, :geofence, nil))

        _, reports ->
          reports
      end)

    signals = TeslaMate.TeslaFleet.Signals.snapshots(ids)

    reports =
      Map.new(snapshots, fn {id, position, state, update} ->
        {id,
         %{
           position: position,
           state: state,
           update: update,
           live: live[id],
           signals: Map.get(signals, id, %{})
         }}
      end)

    %{cars: cars, reports: reports}
  end

  def sleep(%User{} = user, requested_car_id, request \\ 1, month \\ nil) do
    {cars, car} = resolve_vehicle(user, requested_car_id)
    range = SleepRange.resolve(request)
    base = %{car: car, cars: cars, range: range, days: range.days}

    if car do
      %{start_date: since, end_date: until} = range

      states =
        Repo.all(
          from s in State,
            where:
              s.car_id == ^car.id and s.start_date < ^until and
                (is_nil(s.end_date) or s.end_date >= ^since),
            order_by: [asc: s.start_date, asc: s.id],
            select: map(s, [:state, :start_date, :end_date])
        )

      drives =
        Repo.all(
          from d in Drive,
            left_join: a in Position,
            on: a.id == d.start_position_id and a.car_id == d.car_id,
            left_join: b in Position,
            on: b.id == d.end_position_id and b.car_id == d.car_id,
            where:
              d.car_id == ^car.id and d.start_date < ^until and
                (is_nil(d.end_date) or d.end_date >= ^since),
            order_by: [asc: d.start_date, asc: d.id],
            select: %{
              id: d.id,
              start_date: d.start_date,
              end_date: d.end_date,
              first: map(a, [:date, :battery_level, :odometer]),
              last: map(b, [:date, :battery_level, :odometer])
            }
        )

      charges =
        Repo.all(
          from c in ChargingProcess,
            where:
              c.car_id == ^car.id and c.start_date < ^until and
                (is_nil(c.end_date) or c.end_date > ^since),
            select: {c.start_date, c.end_date}
        )

      activities =
        Enum.map(drives, &{:drive, &1.start_date, &1.end_date}) ++
          Enum.map(charges, fn {a, b} -> {:charging, a, b} end)

      samples = CloudStatus.periods(car.id, since, until)
      profile = SleepProfile.between(states, activities, since, until, samples)

      base
      |> Map.merge(%{
        car: Repo.preload(car, :settings),
        earliest: first_state_day(car.id),
        live: unless(range.historical?, do: driving_summary(car.id)),
        state: List.last(states),
        profile: profile,
        reconnect: not range.historical? and TeslaMate.TeslaFleet.reconnect_required?(user),
        parking: SleepProfile.parking(drives, charges, profile)
      })
      |> sleep_panel(month)
    else
      Map.merge(empty_report(cars), base)
    end
  end

  defp first_state_day(id) do
    first =
      from s in State, where: s.car_id == ^id, select: min(s.start_date)

    cloud =
      from s in "fleet_status_samples",
        prefix: "private",
        where: s.car_id == ^id,
        select: type(min(s.observed_at), :utc_datetime_usec)

    [Repo.one(first), Repo.one(cloud)]
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&SleepRange.local_date/1)
    |> Enum.min(Date, fn -> nil end)
  end

  @doc "Reuse the current totals, rechecking access before loading another month of signals."
  def sleep_month(%User{} = user, %{car: %Car{} = car} = report, month) do
    if Accounts.can_access_car?(user, car), do: sleep_panel(report, month)
  end

  defp sleep_panel(%{profile: profile, car: car} = report, month) do
    panel = SleepProfile.panel(profile.timeline, month)
    # High-frequency readings can be much denser than state changes. Query
    # just the displayed calendar days, clipped to the overall time window.
    first = SleepRange.midnight(hd(panel.days).date)
    last = SleepRange.midnight(Date.add(List.last(panel.days).date, 1))
    since = Enum.max([profile.start_date, first], DateTime)
    until = Enum.min([profile.end_date, last], DateTime)
    readings = Observations.ranges(car.id, since, until)

    Map.merge(report, %{
      panel: panel,
      observations: Enum.group_by(readings, & &1.date),
      latest_observation: List.last(readings)
    })
  end

  def home(%User{} = user, requested_car_id \\ nil) do
    {cars, car} = resolve_vehicle(user, requested_car_id)

    if car do
      position = latest_position(car.id)
      live = driving_summary(car.id)
      recent_drives = recent_drives(car.id, 5)
      charges = resolved_charges(car.id, 30)
      today = DateTime.now!("Asia/Shanghai") |> DateTime.to_date()

      %{
        cars: cars,
        car: car,
        live: live,
        position: position,
        state: current_state(car.id),
        update: latest_update(car.id),
        motion: Motion.status(car.id),
        reconnect: TeslaMate.TeslaFleet.reconnect_required?(user),
        signals: TeslaMate.TeslaFleet.Signals.vehicle_snapshot(car),
        location: latest_location(car.id),
        drive_stats: drive_stats(car.id, 30),
        charge_stats: summarize_charges(charges),
        recent_drives: recent_drives,
        recent_drive_energy: drive_energy(recent_drives, car),
        recent_charges:
          if(length(charges) >= 5,
            do: Enum.take(charges, 5),
            else: resolved_charges(car.id, nil, 5)
          ),
        daily_distance: daily_distance(car.id, 14),
        today: today,
        pressures: latest_pressures(car.id)
      }
    else
      empty_report(cars)
    end
  end

  # Fast ticks read just the selected, still-authorized car. Historical
  # aggregates are refreshed separately, never as a consequence of a stream frame.
  def refresh_motion(%User{} = user, %{car: %Car{id: id}} = report) do
    {cars, car} = resolve_vehicle(user, id)

    if car && car.id == id do
      %{
        report
        | cars: cars,
          car: car,
          live: driving_summary(id),
          motion: Motion.status(id),
          reconnect: TeslaMate.TeslaFleet.reconnect_required?(user),
          signals: TeslaMate.TeslaFleet.Signals.vehicle_snapshot(car),
          position: latest_position(id),
          state: current_state(id)
      }
    end
  end

  def refresh_motion(%User{}, _), do: nil
  def refresh_home(%User{} = user, report), do: refresh_motion(user, report) || home(user)

  @doc "Mixed timeline. Page inexpensive identifiers first, then load only the visible events."
  def journey(%User{} = user, requested_car_id, filter, page) do
    {cars, car} = resolve_vehicle(user, requested_car_id)
    page = min(10_000, max(1, Repo.parse_id(page, :integer)))
    filter = if filter in ["drive", "charge", "update"], do: filter, else: "all"
    types = [{"drive", Drive}, {"charge", ChargingProcess}, {"update", Update}]

    if car do
      queries =
        for {kind, schema} <- types, filter == "all" or kind == filter do
          from entry in schema,
            where: entry.car_id == ^car.id,
            select: %{id: entry.id, at: entry.start_date, kind: type(^kind, :string)}
        end

      timeline = Enum.reduce(queries, fn query, acc -> union_all(acc, ^query) end)

      keys =
        Repo.all(
          from t in subquery(timeline),
            order_by: [desc: t.at, desc: t.kind, desc: t.id],
            offset: ^((page - 1) * @page_size),
            limit: ^(@page_size + 1)
        )

      ids = Enum.take(keys, @page_size)

      records =
        Map.new(types, fn {kind, schema} ->
          wanted = for %{kind: ^kind, id: id} <- ids, do: id

          associations =
            case schema do
              Drive -> [:start_address, :end_address, :start_geofence, :end_geofence]
              ChargingProcess -> [:address, :geofence]
              Update -> []
            end

          entries =
            if wanted == [],
              do: [],
              else:
                Repo.all(from row in schema, where: row.car_id == ^car.id and row.id in ^wanted)
                |> Repo.preload(associations)

          {kind, Map.new(entries, &{&1.id, &1})}
        end)

      items = for key <- ids, row = records[key.kind][key.id], do: {key.kind, row}
      %{cars: cars, car: car, page: page, next: length(keys) > @page_size, items: items}
    else
      %{cars: cars, car: nil, page: 1, next: false, items: []}
    end
  end

  def driving(%User{} = user, requested_car_id \\ nil, previous \\ nil) do
    {cars, car} = resolve_vehicle(user, requested_car_id)

    if car do
      drive =
        Drive
        |> where([d], d.car_id == ^car.id)
        |> order_by([d], desc: d.start_date, desc: d.id)
        |> limit(1)
        |> Repo.one()

      stats = driving_samples(drive, previous)
      live = driving_summary(car.id)
      position = latest_position(car.id)

      %{
        cars: cars,
        car: car,
        live: live,
        position: position,
        battery_data: battery_readings(car.id, live, position),
        state: current_state(car.id),
        drive: drive,
        signals: TeslaMate.TeslaFleet.Signals.vehicle_snapshot(car),
        motion: Motion.status(car.id),
        reconnect: TeslaMate.TeslaFleet.reconnect_required?(user),
        speed_history: Motion.history(car.id, DateTime.utc_now()),
        driving_stats: stats,
        metrics: driving_energy(drive, car, stats),
        pressures: latest_pressures(car.id)
      }
    else
      empty_report(cars)
      |> Map.merge(%{state: nil, drive: nil, driving_stats: nil, metrics: %{}})
    end
  end

  defp driving_energy(drive, car, stats) do
    metrics = TeslaMate.DrivingStats.metrics(stats)

    result =
      cond do
        is_nil(drive) ->
          nil

        not is_nil(drive.end_date) ->
          drive_energy([drive], car)[drive.id]

        stats.first && stats.last ->
          interval = %{
            id: drive.id,
            car_id: car.id,
            start_date: stats.first.date,
            end_date: stats.last.date,
            distance: metrics.distance
          }

          official = TeslaMate.TeslaFleet.Energy.drive_energy([interval])[drive.id]
          if official, do: TeslaMate.TripEnergy.calculate(interval, nil, nil, official)

        true ->
          nil
      end

    if result do
      Map.merge(metrics, %{
        net_energy: result.energy_kwh,
        consumption: result.consumption_wh_km,
        energy_source: result.source
      })
    else
      Map.put(metrics, :energy_source, :power_estimate)
    end
  end

  defp driving_samples(nil, _previous), do: TeslaMate.DrivingStats.new(nil)

  defp driving_samples(drive, previous) do
    stats =
      case previous do
        %TeslaMate.DrivingStats{drive_id: id, rebuilt_at: rebuilt_at} when id == drive.id ->
          # Terrain enrichment can update older rows without changing their IDs.
          if DateTime.diff(DateTime.utc_now(), rebuilt_at) < 60,
            do: previous,
            else: TeslaMate.DrivingStats.new(drive.id)

        _ ->
          TeslaMate.DrivingStats.new(drive.id)
      end

    query =
      Position
      |> where(
        [p],
        p.car_id == ^drive.car_id and p.drive_id == ^drive.id and p.id > ^stats.last_id
      )
      |> order_by([p], asc: p.id)
      |> select([p], map(p, [:id, :date, :elevation, :power, :odometer, :rated_battery_range_km]))

    {:ok, stats} =
      Repo.transaction(fn ->
        query
        |> Repo.stream(max_rows: 1000)
        |> Enum.reduce(stats, &TeslaMate.DrivingStats.append(&2, &1))
      end)

    stats
  end

  defp driving_summary(car_id) do
    Vehicles.summary(car_id) |> sanitize_live_location(car_id)
  catch
    :exit, _ -> nil
  end

  def trips(
        %User{} = user,
        requested_car_id,
        requested_days \\ 30,
        requested_page \\ 1,
        kind \\ nil
      ) do
    kind = normalize_kind(:trips, kind)
    days = normalize_days(requested_days)
    {cars, car} = resolve_vehicle(user, requested_car_id)

    if car do
      query =
        car.id
        |> drive_query(days)
        |> filter_drives(kind)

      stats = drive_stats(query)
      pagination = pagination(requested_page, stats.count)
      offset = (pagination.page - 1) * pagination.page_size

      drives =
        query
        |> order_by([d], desc: d.start_date, desc: d.id)
        |> limit(^@page_size)
        |> offset(^offset)
        |> preload([:start_address, :end_address, :start_geofence, :end_geofence])
        |> Repo.all()

      %{
        cars: cars,
        car: car,
        days: days,
        kind: kind,
        pagination: pagination,
        drives: drives,
        drive_energy: drive_energy(drives, car),
        stats: stats,
        daily_distance: daily_distance(query),
        destinations: top_destinations(query, 8)
      }
    else
      empty_report(cars)
      |> Map.merge(%{
        days: days,
        kind: kind,
        drives: [],
        destinations: [],
        pagination: pagination(1, 0)
      })
    end
  end

  def normalize_kind(:trips, kind) when kind in ~w(short long night weekend), do: kind

  def normalize_kind(:charging, kind) when kind in ~w(fast regular unknown unpriced priced),
    do: kind

  def normalize_kind(_, _), do: "all"

  defp drive_query(car_id, days) do
    where(Drive, [d], d.car_id == ^car_id and d.start_date >= ^since(days))
  end

  defp filter_drives(query, "short"), do: where(query, [d], d.distance < 5.0)
  defp filter_drives(query, "long"), do: where(query, [d], d.distance >= 100.0)

  defp filter_drives(query, "night") do
    where(
      query,
      [d],
      fragment("EXTRACT(HOUR FROM ?) NOT BETWEEN 6 AND 21", beijing_timestamp(d.start_date))
    )
  end

  defp filter_drives(query, "weekend") do
    where(query, [d], fragment("EXTRACT(ISODOW FROM ?) >= 6", beijing_timestamp(d.start_date)))
  end

  defp filter_drives(query, _), do: query

  def trip(%User{} = user, drive_id) do
    accessible_ids = accessible_car_ids(user)

    drive =
      Drive
      |> where([d], d.id == ^Repo.parse_id(drive_id, :integer) and d.car_id in ^accessible_ids)
      |> preload([:car, :start_address, :end_address, :start_geofence, :end_geofence])
      |> Repo.one()

    case drive do
      nil ->
        nil

      drive ->
        positions =
          Position
          |> where([p], p.drive_id == ^drive.id and p.car_id == ^drive.car_id)
          |> order_by([p], asc: p.date, asc: p.id)
          |> select([p], %{
            latitude: p.latitude,
            longitude: p.longitude,
            elevation: p.elevation,
            speed: p.speed,
            power: p.power,
            battery_level: p.battery_level,
            date: p.date
          })
          |> Repo.all()

        %{
          drive: drive,
          positions: positions,
          energy: drive_energy([drive], drive.car)[drive.id]
        }
    end
  end

  def battery(%User{} = user, requested_car_id, requested_days \\ 90, trend_params \\ %{}) do
    days = normalize_days(requested_days)
    {cars, car} = resolve_vehicle(user, requested_car_id)

    if car do
      snapshots = battery_history(car.id, days)
      history = capacity_history(car.id, days, snapshots)
      levels = charge_levels(car.id, days, snapshots)
      live = driving_summary(car.id)
      position = latest_position(car.id)

      %{
        cars: cars,
        car: Repo.preload(car, :settings),
        days: days,
        position: position,
        live: live,
        battery_data: battery_readings(car.id, live, position),
        cells: TeslaMate.TeslaFleet.Cells.report(car.id),
        trends: SignalTrends.history(car.id, trend_params),
        history: history.rows,
        history_source: history.source,
        levels: levels,
        degradation: degradation(history.rows)
      }
    else
      empty_report(cars)
      |> Map.merge(%{days: days, history: [], degradation: nil, daily_energy: [], pressures: %{}})
    end
  end

  def tires(%User{} = user, requested_car_id, trend_params \\ %{}) do
    {cars, car} = resolve_vehicle(user, requested_car_id)
    tire_report(cars, car, trend_params, nil)
  end

  defp tire_report(cars, nil, _, _), do: %{cars: cars, car: nil, days: nil}

  defp tire_report(cars, car, params, previous) do
    readings = SignalTrends.latest_tires(car.id)

    trends =
      if previous && previous.car && previous.car.id == car.id do
        SignalTrends.refresh(car.id, previous.trends, previous.readings, readings)
      else
        SignalTrends.history(car.id, Map.put_new(params, "span", "7d"), :tires)
      end

    %{cars: cars, car: car, days: nil, readings: readings, trends: trends}
  end

  def charging(
        %User{} = user,
        requested_car_id,
        requested_days \\ 90,
        requested_page \\ 1,
        kind \\ nil
      ) do
    days = normalize_days(requested_days)
    kind = normalize_kind(:charging, kind)
    {cars, car} = resolve_vehicle(user, requested_car_id)

    if car do
      sessions = car.id |> resolved_charges(days) |> filter_charges(kind)
      stats = summarize_charges(sessions)
      pagination = pagination(requested_page, stats.count)
      offset = (pagination.page - 1) * @page_size
      position = latest_position(car.id)
      live = driving_summary(car.id)

      %{
        cars: cars,
        car: car,
        days: days,
        kind: kind,
        position: position,
        live: live,
        battery_data: battery_readings(car.id, live, position),
        stats: stats,
        pagination: pagination,
        sessions: Enum.slice(sessions, offset, @page_size),
        daily_energy: daily_charge_energy(sessions),
        stations: charging_stations(sessions, 10)
      }
    else
      empty_report(cars)
      |> Map.merge(%{
        days: days,
        kind: kind,
        pagination: pagination(1, 0),
        sessions: [],
        daily_energy: [],
        stations: []
      })
    end
  end

  @doc "Full filtered history, with no fallback to another vehicle on a stale or unauthorized URL."
  def history(%User{} = user, type, requested_car_id, requested_days, kind)
      when type in [:trips, :charging] do
    days = normalize_days(requested_days)
    kind = normalize_kind(type, kind)

    if car = Accounts.get_accessible_car(user, requested_car_id) do
      case type do
        :trips ->
          rows =
            car.id
            |> drive_query(days)
            |> filter_drives(kind)
            |> order_by([d], desc: d.start_date, desc: d.id)
            |> preload([:start_address, :end_address, :start_geofence, :end_geofence])
            |> Repo.all()

          energy = drive_energy(rows, car)
          Enum.map(rows, &{&1, energy[&1.id]})

        :charging ->
          car.id |> resolved_charges(days) |> filter_charges(kind)
      end
    end
  end

  defp filter_charges(sessions, "fast"), do: Enum.filter(sessions, &(&1.fast_charger == true))
  defp filter_charges(sessions, "regular"), do: Enum.filter(sessions, &(&1.fast_charger == false))
  defp filter_charges(sessions, "unknown"), do: Enum.filter(sessions, &is_nil(&1.fast_charger))
  defp filter_charges(sessions, "priced"), do: Enum.reject(sessions, &is_nil(&1.cost))

  defp filter_charges(sessions, "unpriced"),
    do: Enum.filter(sessions, &(is_nil(&1.cost) and not is_nil(&1.end_date)))

  defp filter_charges(sessions, _), do: sessions

  def charge(%User{} = user, session_id) do
    ids = accessible_car_ids(user)

    session =
      ChargingProcess
      |> where([c], c.car_id in ^ids and c.id == ^Repo.parse_id(session_id, :integer))
      |> preload([:car, :address, :geofence])
      |> Repo.one()

    if session do
      samples =
        Charge
        |> where([c], c.charging_process_id == ^session.id)
        |> order_by([c], asc: c.date, asc: c.id)
        |> select(
          [c],
          map(c, [
            :date,
            :charger_power,
            :charger_voltage,
            :charger_actual_current,
            :battery_level,
            :charge_energy_added,
            :outside_temp,
            :rated_battery_range_km,
            :battery_heater_on,
            :fast_charger_brand,
            :fast_charger_type,
            :conn_charge_cable
          ])
        )
        |> Repo.all()

      [resolved] = resolve_charge_energy([session])
      %{session: resolved, samples: samples}
    end
  end

  # Live refreshes only read collector memory and indexed recent samples. The
  # expensive historical aggregates are rebuilt at most once per minute.
  def refresh_battery(%User{} = user, report, :tires, full?) do
    {cars, car} = resolve_vehicle(user, report.car && report.car.id)
    params = get_in(report, [:trends, :range, :params]) || %{}
    tire_report(cars, car, params, if(!full?, do: report))
  end

  def refresh_battery(%User{} = user, report, page, full?)
      when page in [:battery, :charging] do
    requested = report.car && report.car.id
    {cars, car} = resolve_vehicle(user, requested)

    if full? or is_nil(car) or is_nil(report.car) or car.id != report.car.id do
      case page do
        :charging ->
          charging(
            user,
            car && car.id,
            report.days,
            if(car && car.id == requested, do: report.pagination.page, else: 1),
            report.kind
          )

        :battery ->
          battery(
            user,
            car && car.id,
            report.days,
            get_in(report, [:trends, :range, :params]) || %{}
          )
      end
    else
      live = driving_summary(car.id)
      position = latest_position(car.id)

      Map.merge(report, %{
        cars: cars,
        live: live,
        position: position,
        battery_data: battery_readings(car.id, live, position)
      })
      |> then(fn updated ->
        if page == :battery do
          %{
            updated
            | cells: TeslaMate.TeslaFleet.Cells.report(car.id),
              trends:
                SignalTrends.refresh(
                  car.id,
                  report.trends,
                  report.battery_data,
                  updated.battery_data
                )
          }
        else
          updated
        end
      end)
    end
  end

  defp battery_readings(car_id, live, position) do
    # Streaming positions have SOC but omit most charge-state fields. Keep the
    # last complete battery sample available after a collector/VPS restart.
    battery_position =
      Position
      |> where([p], p.car_id == ^car_id and not is_nil(p.usable_battery_level))
      |> order_by([p], desc: p.date, desc: p.id)
      |> limit(1)
      |> Repo.one()

    climate_position =
      Position
      |> where(
        [p],
        p.car_id == ^car_id and (not is_nil(p.inside_temp) or not is_nil(p.outside_temp))
      )
      |> order_by([p], desc: p.date, desc: p.id)
      |> limit(1)
      |> select(
        [p],
        map(p, [
          :date,
          :inside_temp,
          :outside_temp,
          :driver_temp_setting,
          :passenger_temp_setting,
          :is_climate_on
        ])
      )
      |> Repo.one()

    process =
      ChargingProcess
      |> where([c], c.car_id == ^car_id)
      |> order_by([c], desc: c.start_date, desc: c.id)
      |> limit(1)
      |> select([c], c.id)
      |> Repo.one()

    charge =
      if process do
        Charge
        |> where([c], c.charging_process_id == ^process)
        |> order_by([c], desc: c.date, desc: c.id)
        |> limit(1)
        |> Repo.one()
      end

    TeslaMate.BatteryData.readings(live, [charge, battery_position, climate_position, position])
    |> TeslaMate.TeslaFleet.Readings.merge_readings(car_id)
  end

  def analysis(%User{} = user, requested_car_id, requested_days \\ 90) do
    days = normalize_days(requested_days)
    {cars, car} = resolve_vehicle(user, requested_car_id)

    if car do
      car = Repo.preload(car, :settings)
      finish = DateTime.utc_now()
      boundary = DateTime.add(finish, -days, :day)
      previous = DateTime.add(boundary, -days, :day)

      query =
        where(
          Drive,
          [d],
          d.car_id == ^car.id and d.start_date >= ^boundary and d.start_date <= ^finish
        )

      prior =
        where(
          Drive,
          [d],
          d.car_id == ^car.id and d.start_date >= ^previous and d.start_date < ^boundary
        )

      drives =
        query
        |> select(
          [d],
          struct(d, [
            :id,
            :car_id,
            :start_date,
            :end_date,
            :distance,
            :duration_min,
            :outside_temp_avg,
            :start_ideal_range_km,
            :end_ideal_range_km,
            :start_rated_range_km,
            :end_rated_range_km
          ])
        )
        |> Repo.all()

      drive = UsageAnalysis.drives(drives, drive_energy(drives, car))

      {sessions, earlier} =
        car.id
        |> resolved_charges({previous, finish})
        |> Enum.split_with(&(DateTime.compare(&1.start_date, boundary) != :lt))

      charging = UsageAnalysis.charging(sessions, summarize_charges(sessions))
      scores = scores(drive, charging, car.settings.lfp_battery)

      %{
        cars: cars,
        car: car,
        days: days,
        drive: drive,
        charging: charging,
        previous: %{drive: drive_stats(prior), charging: summarize_charges(earlier)},
        scores: scores,
        recommendations: recommendations(drive, charging, scores),
        destinations: top_destinations(query, 5),
        stations: charging_stations(sessions, 5),
        monthly_distance: drive.monthly
      }
    else
      empty_report(cars)
      |> Map.merge(%{
        days: days,
        drive: %{},
        charging: %{},
        scores: %{overall: nil, efficiency: nil, charging: nil, usage: nil},
        recommendations: [],
        destinations: [],
        stations: [],
        monthly_distance: []
      })
    end
  end

  def vehicle_label(%Car{name: name}) when is_binary(name) and name != "", do: name

  def vehicle_label(%Car{marketing_name: marketing_name})
      when is_binary(marketing_name) and marketing_name != "",
      do: marketing_name

  def vehicle_label(%Car{id: id}), do: "车辆 ##{id}"

  def vin_suffix(%Car{vin: vin}) when is_binary(vin) and byte_size(vin) >= 6,
    do: String.slice(vin, -6, 6)

  def vin_suffix(_), do: "未知"

  def address_label(nil), do: "未知位置"

  def address_label(%Address{} = address), do: Address.display_label(address)

  def address_label(%GeoFence{name: name}), do: name

  defp drive_energy(drives, car) do
    range = TeslaMate.Settings.get_global_settings!().preferred_range
    official = TeslaMate.TeslaFleet.Energy.drive_energy(drives)

    Map.new(
      drives,
      &{&1.id, TeslaMate.TripEnergy.calculate(&1, car.efficiency, range, official[&1.id])}
    )
  end

  ## Query helpers

  @doc "Resolve a dashboard selection from the currently authorized cars."
  def resolve_vehicle(%User{} = user, requested_car_id) do
    cars = Accounts.list_accessible_cars(user)

    requested_id = Repo.parse_id(requested_car_id, :smallint)
    requested = Enum.find(cars, &(&1.id == requested_id))

    {cars, requested || List.first(cars)}
  end

  defp accessible_car_ids(user), do: user |> Accounts.list_accessible_cars() |> Enum.map(& &1.id)

  defp latest_position(car_id) do
    Position
    |> where([p], p.car_id == ^car_id)
    |> order_by([p], desc: p.date, desc: p.id)
    |> limit(1)
    |> Repo.one()
    |> TeslaMate.Terrain.with_elevation()
  end

  defp latest_pressures(car_id) do
    Position
    |> where(
      [p],
      p.car_id == ^car_id and
        (not is_nil(p.tpms_pressure_fl) or not is_nil(p.tpms_pressure_fr) or
           not is_nil(p.tpms_pressure_rl) or not is_nil(p.tpms_pressure_rr))
    )
    |> order_by([p], desc: p.date, desc: p.id)
    |> select([p], %{
      fl: p.tpms_pressure_fl,
      fr: p.tpms_pressure_fr,
      rl: p.tpms_pressure_rl,
      rr: p.tpms_pressure_rr,
      measured_at: p.date
    })
    |> limit(1)
    |> Repo.one()
    |> Kernel.||(%{})
  end

  defp current_state(car_id) do
    State
    |> where([s], s.car_id == ^car_id)
    |> order_by([s], desc: s.start_date, desc: s.id)
    |> limit(1)
    |> Repo.one()
  end

  defp latest_update(car_id) do
    Update
    |> where([u], u.car_id == ^car_id)
    |> order_by([u], desc: u.start_date, desc: u.id)
    |> limit(1)
    |> Repo.one()
  end

  defp latest_location(car_id) do
    Drive
    |> where([d], d.car_id == ^car_id)
    |> order_by([d], desc: d.start_date, desc: d.id)
    |> preload([:end_address, :end_geofence, :start_address, :start_geofence])
    |> limit(1)
    |> Repo.one()
    |> case do
      nil ->
        nil

      drive ->
        drive.end_geofence || drive.end_address || drive.start_geofence || drive.start_address
    end
  end

  defp drive_stats(car_id, days) do
    Drive
    |> where([d], d.car_id == ^car_id and d.start_date >= ^since(days))
    |> drive_stats()
  end

  defp drive_stats(query) do
    query
    |> select([d], %{
      count: count(d.id),
      distance: fragment("COALESCE(SUM(?), 0)", d.distance),
      duration_min: fragment("COALESCE(SUM(?), 0)", d.duration_min),
      average_distance: fragment("COALESCE(AVG(?), 0)", d.distance),
      max_speed: max(d.speed_max)
    })
    |> Repo.one()
  end

  defp summarize_charges(sessions) do
    priced = Enum.reject(sessions, &is_nil(&1.cost))

    paired =
      Enum.filter(priced, &(is_number(&1.charge_energy_added) and &1.charge_energy_added > 0))

    loss = Enum.filter(sessions, &is_number(&1.energy.loss_kwh))

    %{
      count: length(sessions),
      energy_added: sum_known(sessions, :charge_energy_added),
      energy_used: sum_known(sessions, :charge_energy_used),
      cost: sum_decimal(sessions, :cost),
      cost_count: length(priced),
      priced_energy_added: sum_decimal(paired, :charge_energy_added),
      paired_cost: sum_decimal(paired, :cost),
      paired_count: length(paired),
      unpriced_count: length(filter_charges(sessions, "unpriced")),
      fast_count: length(filter_charges(sessions, "fast")),
      regular_count: length(filter_charges(sessions, "regular")),
      unknown_count: length(filter_charges(sessions, "unknown")),
      duration_min: sum_field(sessions, :duration_min),
      average_end_level: average_field(sessions, :end_battery_level),
      official_count: Enum.count(sessions, &(&1.energy.battery_source == :fleet_battery)),
      input_count: Enum.count(sessions, &(&1.energy.input_source == :fleet_ac)),
      input_estimate_count:
        Enum.count(
          sessions,
          &(&1.energy.input_source == :power_estimate and is_number(&1.energy.energy_used))
        ),
      loss_kwh: if(loss != [], do: Enum.sum(Enum.map(loss, & &1.energy.loss_kwh))),
      loss_count: length(loss)
    }
  end

  defp sum_field(rows, key), do: rows |> Enum.map(&number(Map.get(&1, key))) |> Enum.sum()

  defp sum_known(rows, key) do
    if Enum.any?(rows, &(not is_nil(Map.get(&1, key)))), do: sum_decimal(rows, key)
  end

  defp sum_decimal(rows, key) do
    Enum.reduce(rows, Decimal.new(0), fn row, total ->
      value =
        case Map.get(row, key) do
          %Decimal{} = decimal -> decimal
          number when is_float(number) -> Decimal.from_float(number)
          number when is_integer(number) -> Decimal.new(number)
          _ -> Decimal.new(0)
        end

      Decimal.add(total, value)
    end)
  end

  defp resolved_charges(car_id, days, limit \\ nil) do
    sessions =
      ChargingProcess
      |> where([c], c.car_id == ^car_id)
      |> maybe_since(days)
      |> then(fn q -> if limit, do: limit(q, ^limit), else: q end)
      |> order_by([c], desc: c.start_date, desc: c.id)
      |> preload([:address, :geofence])
      |> Repo.all()

    resolve_charge_energy(sessions)
  end

  defp resolve_charge_energy([]), do: []

  defp resolve_charge_energy(sessions) do
    ids = Enum.map(sessions, & &1.id)

    types =
      Charge
      |> where([c], c.charging_process_id in ^ids)
      |> group_by([c], c.charging_process_id)
      |> select([c], {c.charging_process_id, fragment("bool_or(?)", c.fast_charger_present)})
      |> Repo.all()
      |> Map.new()

    sessions = Enum.map(sessions, &(Map.from_struct(&1) |> Map.put(:fast_charger, types[&1.id])))
    energy = TeslaMate.TeslaFleet.Energy.charging_energy(sessions)

    Enum.map(sessions, fn session ->
      result = energy[session.id]

      Map.merge(session, %{
        energy: result,
        charge_energy_added: result.energy_added,
        charge_energy_used: result.energy_used
      })
    end)
  end

  defp recent_drives(car_id, limit) do
    Drive
    |> where([d], d.car_id == ^car_id)
    |> order_by([d], desc: d.start_date, desc: d.id)
    |> limit(^limit)
    |> preload([:start_address, :end_address, :start_geofence, :end_geofence])
    |> Repo.all()
  end

  defp maybe_since(query, nil), do: query

  defp maybe_since(query, {start, finish}),
    do: where(query, [c], c.start_date >= ^start and c.start_date <= ^finish)

  defp maybe_since(query, days), do: where(query, [c], c.start_date >= ^since(days))

  defp daily_distance(car_id, days), do: car_id |> drive_query(days) |> daily_distance()

  defp daily_distance(query) do
    query
    |> group_by([d], fragment("?::date", beijing_timestamp(d.start_date)))
    |> order_by([d], fragment("?::date", beijing_timestamp(d.start_date)))
    |> select([d], %{
      period: fragment("?::date", beijing_timestamp(d.start_date)),
      value: fragment("COALESCE(SUM(?), 0)", d.distance)
    })
    |> Repo.all()
  end

  defp daily_charge_energy(sessions) do
    sessions
    |> Enum.group_by(&beijing_day(&1.start_date))
    |> Enum.map(fn {period, rows} ->
      %{
        period: period,
        value: sum_known(rows, :charge_energy_added),
        cost: sum_decimal(rows, :cost)
      }
    end)
    |> Enum.sort_by(& &1.period, Date)
  end

  defp beijing_day(date), do: date |> DateTime.add(8, :hour) |> DateTime.to_date()

  defp capacity_history(car_id, days, snapshots) do
    official = TeslaMate.TeslaFleet.Energy.capacity_history(car_id, since(days))

    if official.rows == [] do
      %{
        source: :range_estimate,
        rows:
          for(row <- snapshots, row.full_range, do: %{period: row.period, value: row.full_range})
      }
    else
      official
    end
  end

  # Reuse the daily aggregation across the range baseline and the observed
  # charge band. A real 0% is useful in the latter but cannot be a divisor.
  defp battery_history(car_id, days) do
    Position
    |> where(
      [p],
      p.car_id == ^car_id and p.date >= ^since(days) and p.date <= ^DateTime.utc_now() and
        p.battery_level >= 0 and p.battery_level <= 100
    )
    |> group_by([p], fragment("?::date", beijing_timestamp(p.date)))
    |> order_by([p], fragment("?::date", beijing_timestamp(p.date)))
    |> select([p], %{
      period: fragment("?::date", beijing_timestamp(p.date)),
      full_range:
        fragment(
          "AVG((? / NULLIF(?, 0)) * 100.0) FILTER (WHERE ? >= 20 AND ? > 0)",
          p.rated_battery_range_km,
          p.battery_level,
          p.battery_level,
          p.rated_battery_range_km
        ),
      low: min(p.battery_level),
      high: max(p.battery_level)
    })
    |> Repo.all()
  end

  defp charge_levels(car_id, days, snapshots) do
    sessions =
      Charge
      |> join(:inner, [c], s in ChargingProcess, on: s.id == c.charging_process_id)
      |> where(
        [c, s],
        s.car_id == ^car_id and c.date >= ^since(days) and c.date <= ^DateTime.utc_now() and
          c.battery_level >= 0 and c.battery_level <= 100
      )
      |> group_by([c], fragment("?::date", beijing_timestamp(c.date)))
      |> select([c], %{
        period: fragment("?::date", beijing_timestamp(c.date)),
        low: min(c.battery_level),
        high: max(c.battery_level)
      })
      |> Repo.all()

    intervals =
      Enum.reduce(snapshots ++ sessions, %{}, fn day, acc ->
        Map.update(acc, day.period, {day.low, day.high}, fn {low, high} ->
          {min(day.low, low), max(day.high, high)}
        end)
      end)

    today = beijing_day(DateTime.utc_now())
    # A rolling 24-hour interval covers parts of two local calendar dates.
    for offset <- 0..days do
      day = Date.add(today, -offset)
      {low, high} = Map.get(intervals, day, {nil, nil})
      %{period: day, low: low, high: high}
    end
  end

  defp degradation(history) when length(history) >= 7 do
    sample_size = min(14, max(div(length(history), 3), 3))
    baseline = history |> Enum.take(sample_size) |> average_field(:value)
    current = history |> Enum.take(-sample_size) |> average_field(:value)

    if baseline && current && baseline > 0 do
      %{
        baseline: baseline,
        sample_days: sample_size,
        current: current,
        loss_percent: (baseline - current) / baseline * 100
      }
    end
  end

  defp degradation(_), do: nil

  defp top_destinations(query, limit) do
    query
    |> join(:left, [d], a in Address, on: is_nil(d.end_geofence_id) and a.id == d.end_address_id)
    |> join(:left, [d, a], g in GeoFence, on: g.id == d.end_geofence_id)
    |> where([d, a, g], not is_nil(a.id) or not is_nil(g.id))
    |> group_by([d, a, g], [g.id, g.name, a.id, a.name, a.road, a.city, a.display_name])
    |> order_by([d, a, g], desc: count(d.id), asc: g.id, asc: a.id)
    |> limit(^limit)
    |> select([d, a, g], %{
      geofence_name: g.name,
      label: fragment("COALESCE(?, ?, ?, ?, ?)", g.name, a.display_name, a.name, a.road, a.city),
      count: count(d.id),
      distance: fragment("COALESCE(SUM(?), 0)", d.distance)
    })
    |> Repo.all()
    |> Enum.map(&format_ranked_address/1)
  end

  defp charging_stations(sessions, limit) do
    sessions
    |> Enum.group_by(
      &if(&1.geofence_id, do: {:fence, &1.geofence_id}, else: {:address, &1.address_id})
    )
    |> Enum.map(fn {_key, rows} ->
      first = hd(rows)

      %{
        label: address_label(first.geofence || first.address),
        count: length(rows),
        energy: sum_known(rows, :charge_energy_added),
        cost: sum_decimal(rows, :cost),
        cost_count: Enum.count(rows, &(not is_nil(&1.cost)))
      }
    end)
    |> Enum.sort_by(&{-&1.count, &1.label})
    |> Enum.take(limit)
  end

  defp format_ranked_address(%{geofence_name: name} = row) when is_binary(name),
    do: Map.delete(row, :geofence_name)

  defp format_ranked_address(row) do
    row
    |> Map.update!(:label, &Address.format_display_name/1)
    |> Map.delete(:geofence_name)
  end

  defp scores(drive, charging, lfp?) do
    efficiency =
      case drive.consumption_wh_km do
        value when is_number(value) -> clamp(round(112 - max(value - 140, 0) * 0.32), 35, 100)
        _ -> nil
      end

    usage =
      if drive.count > 0 do
        short = number(drive.short_trip_ratio)
        night = number(drive.night_trip_ratio)
        clamp(round(100 - short * 18 - night * 8), 55, 100)
      end

    # End level alone cannot establish battery health. Limits depend on the
    # pack and the recommendations shown in the car.
    charging_score =
      if charging.start_count > 0 and not lfp? do
        clamp(round(100 - number(charging.low_start_ratio) * 10), 90, 100)
      end

    values = Enum.reject([efficiency, usage, charging_score], &is_nil/1)

    %{
      efficiency: efficiency,
      usage: usage,
      charging: charging_score,
      overall: if(values == [], do: nil, else: round(Enum.sum(values) / length(values)))
    }
  end

  defp recommendations(drive, charging, scores) do
    []
    |> maybe_recommend(
      drive.count == 0,
      "当前时间范围没有完整行程，扩大时间范围后才能生成驾驶分析。"
    )
    |> maybe_recommend(
      number(drive.short_trip_ratio) >= 0.45,
      "短途行程占比较高，可合并相邻出行，减少频繁唤醒和空调预热带来的额外耗电。"
    )
    |> maybe_recommend(
      number(drive.night_trip_ratio) >= 0.3,
      "夜间出发的行程占三成或以上，安排长途行程时可以预留休息时间。"
    )
    |> maybe_recommend(
      is_number(drive.consumption_wh_km) and drive.consumption_wh_km > 220,
      "近期记录的能耗偏高，可检查胎压、空调使用、低温和高速行驶占比。"
    )
    |> maybe_recommend(
      charging.unpriced_count > 0,
      "有 #{charging.unpriced_count} 次已结束的充电还未记账。补全实付金额后，平均每度成本会更有参考价值。"
    )
    |> maybe_recommend(
      charging.count > 0 and number(charging.low_start_ratio) > 0.25,
      "低于 15% 才开始充电的比例较高，条件允许时可提前补能，减少里程焦虑。"
    )
    |> maybe_recommend(
      not is_nil(scores.overall) and scores.overall >= 85,
      "按当前记录计算的参考分较高。充电上限请以车辆显示的建议和车主手册为准。"
    )
    |> Enum.reverse()
  end

  defp maybe_recommend(items, true, message), do: [message | items]
  defp maybe_recommend(items, false, _message), do: items

  defp sanitize_live_location(%{geofence: %GeoFence{user_id: owner}} = summary, car_id) do
    current_owner =
      Repo.one(from b in Accounts.UserCar, where: b.car_id == ^car_id, select: b.user_id)

    if owner != nil and owner == current_owner,
      do: summary,
      else: Map.put(summary, :geofence, nil)
  end

  defp sanitize_live_location(summary, _car_id), do: summary

  defp empty_report(cars), do: %{cars: cars, car: nil, live: nil, position: nil}

  defp average_field(rows, field) do
    values =
      rows |> Enum.map(&Map.get(&1, field)) |> Enum.reject(&is_nil/1) |> Enum.map(&number/1)

    if values == [], do: nil, else: Enum.sum(values) / length(values)
  end

  defp number(nil), do: 0.0
  defp number(%Decimal{} = value), do: Decimal.to_float(value)
  defp number(value) when is_integer(value), do: value * 1.0
  defp number(value) when is_float(value), do: value
  defp number(_), do: 0.0

  defp normalize_days(days) when is_integer(days) and days in @allowed_ranges, do: days

  defp normalize_days(days) when is_binary(days) do
    case Repo.parse_id(days, :smallint) do
      value when value in @allowed_ranges -> value
      _ -> 30
    end
  end

  defp normalize_days(_), do: 30

  defp pagination(requested_page, total_count) do
    total_pages = max(div(total_count + @page_size - 1, @page_size), 1)
    page = page_number(requested_page, total_pages)

    %{
      page: page,
      page_size: @page_size,
      total_count: total_count,
      total_pages: total_pages,
      from: if(total_count == 0, do: 0, else: (page - 1) * @page_size + 1),
      to: min(page * @page_size, total_count)
    }
  end

  # A page is an offset within a result set, not a database identifier. Cap
  # oversized, numeric requests at the final page without parsing huge integers.
  defp page_number(page, total) when is_integer(page), do: clamp(page, 1, total)

  defp page_number(page, total) when is_binary(page) do
    digits = String.trim_leading(page, "0")

    cond do
      not Regex.match?(~r/^[0-9]+\z/, digits) -> 1
      byte_size(digits) > byte_size(Integer.to_string(total)) -> total
      true -> min(String.to_integer(digits), total)
    end
  end

  defp page_number(_, _), do: 1

  defp since(days), do: DateTime.add(DateTime.utc_now(), -days, :day)
  defp clamp(value, minimum, maximum), do: value |> max(minimum) |> min(maximum)
end
