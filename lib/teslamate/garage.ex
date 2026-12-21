defmodule TeslaMate.Garage do
  @moduledoc "Vehicle records built only from authorized local history. Group by local calendar time."
  import Ecto.Query
  alias TeslaMate.{Fleet, Repo}
  alias TeslaMate.Accounts.User
  alias TeslaMate.Log.{Drive, ChargingProcess, Update}
  alias TeslaMate.TeslaFleet.{Readings, Signals}

  def report(%User{} = user, requested, year) do
    {cars, car} = Fleet.resolve_vehicle(user, requested)

    if car do
      car = Repo.preload(car, :settings)
      id = car.id

      trips =
        Repo.one(
          from d in Drive,
            where: d.car_id == ^id and not is_nil(d.end_date),
            select: %{
              count: count(d.id),
              distance: sum(d.distance),
              minutes: sum(d.duration_min),
              start: min(d.start_date)
            }
        )

      charges =
        Repo.one(
          from c in ChargingProcess,
            where: c.car_id == ^id and not is_nil(c.end_date),
            select: %{
              count: count(c.id),
              energy: sum(c.charge_energy_added),
              cost: sum(c.cost),
              priced: count(c.cost),
              start: min(c.start_date)
            }
        )

      updates =
        Repo.all(
          from u in Update,
            where: u.car_id == ^id,
            order_by: [desc: u.start_date, desc: u.id],
            limit: 6,
            select: map(u, [:id, :version, :start_date, :end_date])
        )

      earliest =
        Enum.reject([trips.start, charges.start], &is_nil/1) |> Enum.min(DateTime, fn -> nil end)

      records =
        for key <- [:distance, :duration_min, :ascent], into: %{} do
          query =
            from d in Drive,
              where: d.car_id == ^id and not is_nil(d.end_date) and not is_nil(field(d, ^key)),
              order_by: [desc: field(d, ^key), desc: d.id],
              limit: 1,
              select: %{id: d.id, value: field(d, ^key), date: d.start_date}

          {key, Repo.one(query)}
        end

      biggest =
        Repo.one(
          from c in ChargingProcess,
            where:
              c.car_id == ^id and not is_nil(c.end_date) and not is_nil(c.charge_energy_added),
            order_by: [desc: c.charge_energy_added, desc: c.id],
            limit: 1,
            select: %{id: c.id, value: c.charge_energy_added, date: c.start_date}
        )

      {years, current, months} = months(id, year)

      %{
        car: car,
        cars: cars,
        trips: trips,
        charges: charges,
        updates: updates,
        records: Map.put(records, :energy, biggest),
        first: earliest,
        years: years,
        year: current,
        months: months,
        reception: Readings.reception([id])[id],
        signals: Signals.snapshot(id)
      }
    else
      %{car: nil, cars: cars}
    end
  end

  defp months(id, requested) do
    # A full join preserves months that have only a drive or only a charge.
    data =
      Repo.query!(
        """
        WITH runs AS (
          SELECT date_trunc('month',start_date+interval '8 hours')::date AS m,
                 count(*) AS trips, sum(distance)::double precision AS km
            FROM drives WHERE car_id=$1 AND end_date IS NOT NULL GROUP BY 1
        ), charges AS (
          SELECT date_trunc('month',start_date+interval '8 hours')::date AS m,
                 count(*) AS sessions, sum(charge_energy_added)::double precision AS added,
                 sum(cost)::double precision AS cost, count(cost) AS priced
            FROM charging_processes WHERE car_id=$1 AND end_date IS NOT NULL GROUP BY 1
        )
        SELECT m,trips,km,sessions,added,cost,priced
          FROM runs FULL JOIN charges USING(m) ORDER BY m DESC
        """,
        [id]
      ).rows

    years = data |> Enum.map(fn [date | _] -> date.year end) |> Enum.uniq()
    selected = Repo.parse_id(requested, :integer)
    year = if selected in years, do: selected, else: List.first(years)

    rows =
      for [date, trips, km, sessions, kwh, cost, priced] <- data, date.year == year do
        %{
          month: date.month,
          trips: trips,
          km: km,
          sessions: sessions,
          energy: kwh,
          cost: cost,
          priced: priced
        }
      end

    peak = Enum.max([1 | Enum.map(rows, &(&1.km || 0))])
    {years, year, Enum.map(rows, &Map.put(&1, :width, Float.round(100 * (&1.km || 0) / peak, 2)))}
  end
end
