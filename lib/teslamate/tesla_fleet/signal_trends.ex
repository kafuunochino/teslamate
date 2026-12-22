defmodule TeslaMate.TeslaFleet.SignalTrends do
  @moduledoc """
  Vehicle-measured temperatures, pack voltage and wheel pressures. Only called after Fleet
  resolves car access. The chart has no dependency on the vehicle API.
  """
  alias TeslaMate.{Repo, SleepRange}
  alias TeslaMate.TeslaFleet.TrendSeries

  @presets [
    {"1h", "1 小时"},
    {"6h", "6 小时"},
    {"24h", "24 小时"},
    {"7d", "7 天"},
    {"30d", "30 天"},
    {"90d", "90 天"},
    {"180d", "半年"},
    {"365d", "1 年"}
  ]
  @battery %{
    "InsideTemp" => :inside_temp,
    "PackVoltage" => :pack_voltage,
    "ModuleTempMin" => :module_temp_min,
    "ModuleTempMax" => :module_temp_max
  }
  @tires %{
    "TpmsPressureFl" => :fl,
    "TpmsPressureFr" => :fr,
    "TpmsPressureRl" => :rl,
    "TpmsPressureRr" => :rr
  }

  defp keys(:tires), do: @tires
  defp keys(:battery), do: @battery

  def presets, do: @presets

  # Duplicate messages are idempotent. Late arrivals go into history without
  # replacing a newer reading in the live cache.
  def record(car_id, field, value, date)
      when field in ~w(InsideTemp PackVoltage) or is_map_key(@tires, field) do
    table = if is_map_key(@tires, field), do: "fleet_tire_samples", else: "fleet_battery_samples"

    Repo.insert_all(
      table,
      [%{car_id: car_id, field: field, measured_at: date, value: value && value * 1.0}],
      prefix: "private",
      on_conflict: :nothing
    )
  end

  def record(_, _, _, _), do: :ok

  def range(request, now \\ DateTime.utc_now()) do
    case request do
      %{} = params when is_map_key(params, "from") or is_map_key(params, "to") ->
        window = SleepRange.resolve(params, now)

        if window.error do
          %{range(%{}, now) | error: window.error}
        else
          Map.merge(window, %{span: nil, params: SleepRange.params(window)})
        end

      %{"span" => hours} when hours in ["1h", "6h"] ->
        start = DateTime.add(now, if(hours == "1h", do: -1, else: -6), :hour)

        %{SleepRange.resolve(1, now) | start_date: start, from: SleepRange.local_date(start)}
        |> Map.merge(%{span: hours, params: %{"span" => hours}})

      _ ->
        span = if is_map(request), do: request["span"]

        {label, days} =
          case span do
            "7d" -> {span, 7}
            "30d" -> {span, 30}
            "90d" -> {span, 90}
            "180d" -> {span, 180}
            "365d" -> {span, 365}
            _ -> {"24h", 1}
          end

        SleepRange.resolve(days, now) |> Map.merge(%{span: label, params: %{"span" => label}})
    end
  end

  def history(car_id, request, group \\ :battery, now \\ DateTime.utc_now()) do
    window = range(request, now)
    %{range: window, group: group, loaded_at: now, series: samples(car_id, window, group)}
  end

  def refresh(car_id, previous, old_data, data, now \\ DateTime.utc_now()) do
    changed? = Enum.any?(Map.values(keys(previous.group)), &(old_data[&1] != data[&1]))
    age = DateTime.diff(now, previous.loaded_at)

    if changed? and not previous.range.historical? and (previous.range.days <= 7 or age >= 30) do
      history(car_id, previous.range.params, previous.group, now)
    else
      previous
    end
  end

  # Each wheel has its own timestamp. Older positions can have one or more
  # missing wheels. Read only those four columns, even on a fresh session.
  def latest_tires(car_id, now \\ DateTime.utc_now()) do
    %{rows: rows} =
      Repo.query!(
        """
        SELECT w.field, pos.at, pos.value, live.measured_at, live.data
        FROM (VALUES ('TpmsPressureFl',1),('TpmsPressureFr',2),
                     ('TpmsPressureRl',3),('TpmsPressureRr',4)) AS w(field,idx)
        LEFT JOIN LATERAL (
          SELECT p.date AS at, t.value::double precision AS value
          FROM positions p
          CROSS JOIN LATERAL (
            SELECT (ARRAY[p.tpms_pressure_fl,p.tpms_pressure_fr,p.tpms_pressure_rl,p.tpms_pressure_rr])[w.idx]
          ) AS t(value)
          WHERE car_id=$1 AND (tpms_pressure_fl IS NOT NULL OR tpms_pressure_fr IS NOT NULL
               OR tpms_pressure_rl IS NOT NULL OR tpms_pressure_rr IS NOT NULL)
            AND t.value BETWEEN 0 AND 20
          ORDER BY p.date DESC, p.id DESC LIMIT 1
        ) AS pos ON true
        LEFT JOIN fleet_readings live ON live.car_id=$1 AND live.field=w.field
        """,
        [car_id]
      )

    Map.new(rows, fn [field, saved_at, saved, live_at, data] ->
      value = data && data["value"]

      reading =
        cond do
          live_at && (is_nil(saved_at) or NaiveDateTime.compare(live_at, saved_at) != :lt) ->
            date = DateTime.from_naive!(live_at, "Etc/UTC")

            if is_number(value) and value >= 0 and value <= 20 and data["invalid"] == false do
              %{
                value: value,
                measured_at: date,
                source: :telemetry,
                fresh?: DateTime.diff(now, date) in -5..60
              }
            end

          saved_at ->
            %{
              value: saved,
              measured_at: DateTime.from_naive!(saved_at, "Etc/UTC"),
              source: :record,
              fresh?: false
            }

          true ->
            nil
        end

      {Map.fetch!(@tires, field), reading}
    end)
  end

  # Read old positions once for all four tires. Restrict both sources by the
  # resolved vehicle and window, and never load a location column. A NULL
  # field denotes a legacy row, ordered after telemetry at the same instant.
  defp source(:tires) do
    """
    SELECT measured_at, field, 0 AS id, value, NULL::float8, NULL::float8, NULL::float8
    FROM private.fleet_tire_samples
    WHERE car_id=$1 AND measured_at >= $2 AND measured_at < $3
    UNION ALL
    SELECT date, NULL, id, tpms_pressure_fl::float8, tpms_pressure_fr::float8,
                          tpms_pressure_rl::float8, tpms_pressure_rr::float8
    FROM positions
    WHERE car_id=$1 AND date >= $2 AND date < $3
      AND (tpms_pressure_fl IS NOT NULL OR tpms_pressure_fr IS NOT NULL
           OR tpms_pressure_rl IS NOT NULL OR tpms_pressure_rr IS NOT NULL)
    ORDER BY measured_at DESC, field DESC NULLS LAST, id DESC
    """
  end

  defp source(:battery) do
    """
    SELECT measured_at, field, 0 AS id, value FROM private.fleet_battery_samples
    WHERE car_id=$1 AND measured_at >= $2 AND measured_at < $3
    UNION ALL
    SELECT date, NULL, id, inside_temp::float8 FROM positions
    WHERE car_id=$1 AND date >= $2 AND date < $3 AND inside_temp IS NOT NULL
      AND inside_temp BETWEEN -100 AND 250
    UNION ALL
    SELECT measured_at, kind, 0, value FROM battery_extrema
    WHERE car_id=$1 AND measured_at >= $2 AND measured_at < $3
      AND kind IN ('ModuleTempMin','ModuleTempMax') AND (value IS NOT NULL OR invalid)
    ORDER BY measured_at DESC, field DESC NULLS LAST, id DESC
    """
  end

  defp samples(car_id, window, group) do
    args = [car_id, window.start_date, window.end_date]
    initial = Map.new(keys(group), fn {_, key} -> {key, %TrendSeries{}} end)

    {:ok, series} =
      Repo.transaction(fn ->
        Ecto.Adapters.SQL.stream(Repo, source(group), args, max_rows: 2048, log: false)
        |> Enum.reduce(initial, fn batch, state -> Enum.reduce(batch.rows, state, &collect/2) end)
      end)

    Map.new(series, fn {key, item} -> {key, TrendSeries.finish(item)} end)
  end

  defp collect([at, nil, _id, fl, fr, rl, rr], series) do
    %{
      series
      | fl: wheel(series.fl, at, fl),
        fr: wheel(series.fr, at, fr),
        rl: wheel(series.rl, at, rl),
        rr: wheel(series.rr, at, rr)
    }
  end

  defp collect([at, nil, _id, value], series),
    do: %{series | inside_temp: TrendSeries.add(series.inside_temp, at, value, :record)}

  defp collect([at, field, _id, value | _], series) do
    key = @tires[field] || Map.fetch!(@battery, field)
    Map.update!(series, key, &TrendSeries.add(&1, at, value, :telemetry))
  end

  defp wheel(series, at, value) when is_number(value) and value >= 0 and value <= 20,
    do: TrendSeries.add(series, at, value, :record)

  defp wheel(series, _, _), do: series
end
