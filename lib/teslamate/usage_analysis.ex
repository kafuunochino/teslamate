defmodule TeslaMate.UsageAnalysis do
  @moduledoc """
  Read-only roll-ups for the car selected by Fleet. Times are grouped by
  departure in Beijing. Energy intensity uses paired, positive-distance trips,
  so missing energy or a zero-distance record cannot bias the denominator.
  """

  def drives(drives, energy) do
    rows =
      Enum.map(drives, fn drive ->
        local = DateTime.add(drive.start_date, 8, :hour)
        day = DateTime.to_date(local)

        %{
          day: day,
          weekday: Date.day_of_week(day),
          hour: local.hour,
          distance: drive.distance,
          duration: drive.duration_min,
          temp: number(drive.outside_temp_avg),
          energy: energy[drive.id]
        }
      end)

    days = Enum.group_by(rows, & &1.day)

    timed =
      Enum.filter(rows, &(is_number(&1.distance) and is_number(&1.duration) and &1.duration > 0))

    known = Enum.filter(rows, &is_number(&1.energy.energy_kwh))
    measured = Enum.filter(rows, &is_number(&1.distance))

    %{
      count: length(rows),
      distance: total(measured, :distance),
      duration_min: total(rows, :duration),
      active_days: map_size(days),
      average_speed: ratio(total(timed, :distance) * 60, total(timed, :duration)),
      average_trip: ratio(total(measured, :distance), length(measured)),
      official_count: Enum.count(known, &(&1.energy.source == :fleet_battery)),
      energy_count: length(known),
      energy_kwh: if(known != [], do: Enum.sum(Enum.map(known, & &1.energy.energy_kwh))),
      consumption_wh_km: consumption(known),
      short_trip_ratio: fraction(measured, &(&1.distance < 5)),
      long_trip_ratio: fraction(measured, &(&1.distance >= 100)),
      night_trip_ratio: fraction(rows, &(&1.hour < 6 or &1.hour >= 22)),
      weekend_ratio: fraction(rows, &(&1.weekday > 5)),
      busiest: busiest(days),
      heatmap: heatmap(rows),
      lengths: distribution(measured, &distance_band(&1.distance), ~w(<5 5–20 20–50 50–100 ≥100)),
      temperatures:
        distribution(
          Enum.filter(rows, &is_number(&1.temp)),
          &temperature_band(&1.temp),
          ~w(<0 0–10 10–20 20–30 ≥30)
        ),
      monthly:
        rows
        |> Enum.group_by(&Date.beginning_of_month(&1.day))
        |> Enum.map(fn {month, trips} -> %{period: month, value: total(trips, :distance)} end)
        |> Enum.sort_by(& &1.period, Date)
    }
  end

  def charging(sessions, summary) do
    starts = for %{start_battery_level: value} <- sessions, value in 0..100, do: value
    finishes = for %{end_battery_level: value} <- sessions, value in 0..100, do: value

    Map.merge(summary, %{
      energy: summary.energy_added,
      start_count: length(starts),
      end_count: length(finishes),
      average_start_level: ratio(Enum.sum(starts), length(starts)),
      average_end_level: ratio(Enum.sum(finishes), length(finishes)),
      low_start_ratio: fraction(starts, &(&1 < 15)),
      high_finish_ratio: fraction(finishes, &(&1 > 85)),
      night_ratio:
        fraction(sessions, fn row ->
          hour = DateTime.add(row.start_date, 8, :hour).hour
          hour < 6 or hour >= 22
        end)
    })
  end

  defp consumption(rows) do
    paired =
      Enum.filter(
        rows,
        &(is_number(&1.distance) and &1.distance > 0 and is_number(&1.energy.energy_kwh))
      )

    sum = Enum.sum(Enum.map(paired, & &1.energy.energy_kwh))
    ratio(sum * 1000, total(paired, :distance))
  end

  defp busiest(days) do
    days
    |> Enum.map(fn {date, trips} ->
      %{date: date, count: length(trips), distance: total(trips, :distance)}
    end)
    |> Enum.max_by(&{&1.distance, Date.to_gregorian_days(&1.date)}, fn -> nil end)
  end

  defp heatmap(rows) do
    by_time = Enum.group_by(rows, &{&1.weekday, div(&1.hour, 2) * 2})
    peak = by_time |> Map.values() |> Enum.map(&length/1) |> Enum.max(fn -> 1 end)

    for weekday <- 1..7 do
      for hour <- 0..22//2 do
        trips = Map.get(by_time, {weekday, hour}, [])

        %{
          weekday: weekday,
          hour: hour,
          count: length(trips),
          distance: total(trips, :distance),
          duration: total(trips, :duration),
          intensity: ceil(length(trips) * 5 / peak)
        }
      end
    end
  end

  defp distribution(rows, bucket, labels) do
    buckets = Enum.group_by(rows, bucket)

    for {label, index} <- Enum.with_index(labels) do
      trips = Map.get(buckets, index, [])

      %{
        label: label,
        count: length(trips),
        distance: total(trips, :distance),
        ratio: ratio(length(trips), length(rows)),
        consumption: consumption(trips)
      }
    end
  end

  defp temperature_band(temp) when temp < 0, do: 0
  defp temperature_band(temp) when temp < 10, do: 1
  defp temperature_band(temp) when temp < 20, do: 2
  defp temperature_band(temp) when temp < 30, do: 3
  defp temperature_band(_), do: 4
  defp distance_band(km) when km < 5, do: 0
  defp distance_band(km) when km < 20, do: 1
  defp distance_band(km) when km < 50, do: 2
  defp distance_band(km) when km < 100, do: 3
  defp distance_band(_), do: 4

  defp total(rows, key), do: Enum.reduce(rows, 0, &((&1[key] || 0) + &2))
  defp fraction([], _), do: nil

  defp fraction(rows, predicate),
    do: Decimal.div(Decimal.new(Enum.count(rows, predicate)), Decimal.new(length(rows)))

  defp ratio(_, n) when n <= 0, do: nil
  defp ratio(value, count), do: value / count
  defp number(%Decimal{} = value), do: Decimal.to_float(value)
  defp number(value), do: value
end
