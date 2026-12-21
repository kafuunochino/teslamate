defmodule TeslaMate.ActivityCalendar do
  @moduledoc """
  Vehicle activity by local start date. Summaries group records in PostgreSQL.
  Only the selected day's drives and sessions need location details.
  """
  import Ecto.Query
  alias TeslaMate.Accounts.{User, UserCar}
  alias TeslaMate.{Fleet, Repo}
  alias TeslaMate.Locations.GeoFence
  alias TeslaMate.Log.{ChargingProcess, Drive, Update}

  @zone "Asia/Shanghai"
  @empty %{drives: 0, km: 0.0, charges: 0, priced: 0, cost: nil, updates: 0}

  def read(%User{} = user, requested_car, date) do
    {cars, car} = Fleet.resolve_vehicle(user, requested_car)
    base = %{cars: cars, car: car}
    if car, do: Map.merge(base, calendar(car.id, date)), else: base
  end

  defp calendar(id, requested) do
    now = DateTime.utc_now()
    today = local_day(now)
    {first, latest} = bounds(id, now, today)
    day = parse_date(requested, latest, first.year, today)
    start = Date.new!(day.year, 1, 1)
    from = midnight(start)
    to = Date.new!(day.year + 1, 1, 1) |> midnight() |> earlier(now)

    updates =
      range(Update, id, from, to) |> order_by([u], desc: u.start_date, desc: u.id) |> Repo.all()

    days = daily_totals(id, from, to, updates)
    monthly = Enum.group_by(days, fn {date, _} -> date.month end)

    months =
      for month <- 1..12 do
        dates = Map.get(monthly, month, [])

        target =
          Enum.reduce(dates, Date.new!(day.year, month, 1), fn {date, _}, current ->
            if Date.after?(date, current), do: date, else: current
          end)

        summarize(dates)
        |> Map.merge(%{month: month, target: target, future?: Date.after?(target, today)})
      end

    %{
      first: first,
      latest: latest,
      today: today,
      date: day,
      days: days,
      year: summarize(days),
      months: months,
      month: Enum.at(months, day.month - 1),
      updates: updates,
      events: events(id, day, now, updates)
    }
  end

  defp parse_date(requested, default, earliest, today)
       when is_binary(requested) and byte_size(requested) == 10 do
    case Date.from_iso8601(requested) do
      {:ok, date} when date.year >= earliest ->
        if Date.after?(date, today), do: today, else: date

      _ ->
        default
    end
  end

  defp parse_date(_, default, _, _), do: default

  defp bounds(id, now, today) do
    dates =
      for schema <- [Drive, ChargingProcess, Update],
          date <-
            Repo.one(
              from e in schema,
                where: e.car_id == ^id and e.start_date <= ^now,
                select: [min(e.start_date), max(e.start_date)]
            ),
          not is_nil(date),
          do: local_day(date)

    Enum.min_max_by(dates, &Date.to_gregorian_days/1, fn -> {today, today} end)
  end

  defp range(schema, id, left, right) do
    from e in schema, where: e.car_id == ^id and e.start_date >= ^left and e.start_date < ^right
  end

  # PostgreSQL stores these UTC timestamps without a time zone.
  defmacrop local_date(field) do
    quote do
      type(
        fragment("(? AT TIME ZONE 'UTC' AT TIME ZONE 'Asia/Shanghai')::date", unquote(field)),
        :date
      )
    end
  end

  defp daily_totals(id, left, right, updates) do
    drives =
      from d in range(Drive, id, left, right),
        group_by: local_date(d.start_date),
        select: {local_date(d.start_date), count(d.id), sum(d.distance)}

    charges =
      from c in range(ChargingProcess, id, left, right),
        group_by: local_date(c.start_date),
        select: {local_date(c.start_date), count(c.id), count(c.cost), sum(c.cost)}

    days =
      Map.new(Repo.all(drives), fn {date, count, km} ->
        {date, %{@empty | drives: count, km: km || 0.0}}
      end)

    days =
      Enum.reduce(Repo.all(charges), days, fn {date, count, priced, cost}, acc ->
        Map.put(acc, date, %{
          Map.get(acc, date, @empty)
          | charges: count,
            priced: priced,
            cost: cost
        })
      end)

    Enum.reduce(updates, days, fn u, acc ->
      day = local_day(u.start_date)
      Map.update(acc, day, %{@empty | updates: 1}, &%{&1 | updates: &1.updates + 1})
    end)
  end

  defp summarize(entries) do
    Enum.reduce(entries, Map.put(@empty, :days, 0), fn {_, row}, total ->
      %{
        days: total.days + 1,
        km: total.km + row.km,
        drives: total.drives + row.drives,
        charges: total.charges + row.charges,
        priced: total.priced + row.priced,
        cost: add(total.cost, row.cost),
        updates: total.updates + row.updates
      }
    end)
  end

  defp add(nil, cost), do: cost
  defp add(total, nil), do: total
  defp add(total, cost), do: Decimal.add(total, cost)

  defp events(id, date, now, updates) do
    left = midnight(date)
    right = date |> Date.add(1) |> midnight() |> earlier(now)

    owner = from uc in UserCar, where: uc.car_id == ^id, select: uc.user_id

    fences =
      from g in GeoFence,
        where:
          g.user_id in subquery(owner) or
            (is_nil(g.user_id) and not exists(subquery(owner)))

    trips =
      range(Drive, id, left, right)
      |> Repo.all()
      |> Repo.preload([
        :start_address,
        :end_address,
        start_geofence: fences,
        end_geofence: fences
      ])
      |> Enum.map(&{:drive, &1})

    sessions =
      range(ChargingProcess, id, left, right)
      |> Repo.all()
      |> Repo.preload([:address, geofence: fences])
      |> Enum.map(&{:charge, &1})

    software = for u <- updates, local_day(u.start_date) == date, do: {:update, u}

    (trips ++ sessions ++ software)
    |> Enum.sort_by(fn {kind, row} ->
      {DateTime.to_unix(row.start_date, :microsecond), kind, row.id}
    end)
  end

  defp earlier(a, b), do: if(DateTime.before?(a, b), do: a, else: b)
  defp local_day(time), do: time |> DateTime.shift_zone!(@zone) |> DateTime.to_date()

  defp midnight(day),
    do: day |> DateTime.new!(~T[00:00:00], @zone) |> DateTime.shift_zone!("Etc/UTC")
end
