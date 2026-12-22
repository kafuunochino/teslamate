defmodule TeslaMate.TeslaFleet.Observations do
  @moduledoc """
  Display actual telemetry alongside state history. Group nearby timestamps
  only for drawing, without classifying the time between them as online.
  """
  alias TeslaMate.Repo

  def ranges(id, since, until) do
    %{rows: rows} =
      Repo.query!(
        """
          WITH readings AS (
            SELECT occurred_at AS at, kind FROM private.fleet_events
              WHERE car_id = $1 AND occurred_at >= $2 AND occurred_at < $3 AND source = 'telemetry'
            UNION ALL
            SELECT measured_at, NULL FROM battery_extrema
              WHERE car_id = $1 AND measured_at >= $2 AND measured_at < $3 AND value IS NOT NULL
            UNION ALL
            SELECT measured_at, NULL FROM private.fleet_tire_samples
              WHERE car_id = $1 AND measured_at >= $2 AND measured_at < $3 AND value IS NOT NULL
            UNION ALL
            SELECT measured_at, NULL FROM private.fleet_battery_samples
              WHERE car_id = $1 AND measured_at >= $2 AND measured_at < $3 AND value IS NOT NULL
            UNION ALL
            SELECT measured_at, NULL FROM fleet_energy_samples
              WHERE car_id = $1 AND measured_at >= $2 AND measured_at < $3 AND value IS NOT NULL
            UNION ALL
            SELECT measured_at, CASE WHEN kmh > 0 THEN 'drive' END FROM private.fleet_speed_samples
              WHERE car_id = $1 AND measured_at >= $2 AND measured_at < $3
            UNION ALL
            SELECT measured_at, NULL FROM fleet_readings
              WHERE car_id = $1 AND measured_at >= $2 AND measured_at < $3 AND data->>'invalid' = 'false'
          ), instants AS (
            SELECT at, bool_or(kind = 'drive') driving, bool_or(kind = 'charge') charging
            FROM readings GROUP BY at
          ), boundaries AS (
            SELECT *, at - lag(at) OVER (ORDER BY at) > interval '120 seconds' AS boundary
            FROM instants
          ), bands AS (
            SELECT *, count(*) FILTER (WHERE boundary) OVER (ORDER BY at) AS band
            FROM boundaries
          )
          SELECT min(at), max(at), count(*), bool_or(driving), bool_or(charging)
          FROM bands GROUP BY band, (at + interval '8 hours')::date ORDER BY min(at)
        """,
        [id, since, until]
      )

    Enum.map(rows, fn [first, last, count, drive, charge] ->
      a = DateTime.from_naive!(first, "Etc/UTC")
      b = DateTime.from_naive!(last, "Etc/UTC")
      local = DateTime.shift_zone!(a, "Asia/Shanghai")
      offset = Time.diff(DateTime.to_time(local), ~T[00:00:00])

      kind =
        cond do
          drive -> :drive
          charge -> :charge
          true -> :telemetry
        end

      %{
        start: DateTime.to_unix(a),
        finish: DateTime.to_unix(b),
        date: DateTime.to_date(local),
        count: count,
        kind: kind,
        left: offset / 864,
        width: max(1, DateTime.diff(b, a)) / 864
      }
    end)
  end
end
