defmodule TeslaMate.TeslaFleet.Cells do
  @moduledoc """
  Per-ID evidence from Tesla's extrema stream. Only values with an identifier
  in the same vehicle payload are attributed. A brick ID is not a module ID.
  Colours describe a simultaneous spread, not a diagnosis of a particular cell.
  """
  alias TeslaMate.Repo
  @voltage ~w(BrickVoltageMin BrickVoltageMax)
  @temperature ~w(ModuleTempMin ModuleTempMax)
  @all @voltage ++ @temperature

  def companions(fields) do
    Enum.reduce([@voltage, @temperature], fields, fn [low, high], acc ->
      acc
      |> Map.update!(high, &Map.put(&1, "include_fields", ["Num" <> high, low, "Num" <> low]))
      |> Map.update!(low, &Map.put(&1, "include_fields", ["Num" <> low, high, "Num" <> high]))
    end)
  end

  def record(car_id, "Num" <> kind, number, at) when kind in @all and is_number(number) do
    if trunc(number) == number, do: write(car_id, kind, :number, trunc(number), at)
  end

  def record(car_id, kind, value, at) when kind in @all and is_number(value),
    do: write(car_id, kind, :value, value * 1.0, at)

  def record(car_id, kind, nil, at) when kind in @temperature,
    do: write(car_id, kind, :invalid, true, at)

  def record(_, _, _, _), do: :ok

  defp write(car_id, kind, key, value, at) do
    entry = Map.put(%{car_id: car_id, kind: kind, measured_at: at}, key, value)

    Repo.insert_all("battery_extrema", [entry],
      conflict_target: [:car_id, :measured_at, :kind],
      on_conflict: {:replace, [key]}
    )
  end

  def report(car_id, now \\ DateTime.utc_now()) do
    # Bound the history scan to the most recent 10k payloads per vehicle.
    # Keep the newest complete pair for each observed number separately.
    %{rows: rows} =
      Repo.query!(
        """
          WITH latest AS (
            SELECT DISTINCT ON (kind, number) kind, number, measured_at, value
            FROM battery_extrema
            WHERE car_id=$1 AND number IS NOT NULL AND value IS NOT NULL
            ORDER BY kind DESC, number DESC, measured_at DESC
          )
          SELECT l.kind, l.number, l.measured_at, l.value, r.value
          FROM latest l LEFT JOIN battery_extrema r
            ON r.car_id=$1 AND r.measured_at=l.measured_at AND
               r.kind=CASE WHEN l.kind LIKE '%Max' THEN replace(l.kind,'Max','Min')
                           ELSE replace(l.kind,'Min','Max') END
          ORDER BY l.measured_at DESC, l.kind
        """,
        [car_id]
      )

    # Limit each series separately so a burst of voltage readings cannot
    # evict the last valid temperatures. A mismatched ID is left blank.
    %{rows: history} =
      Repo.query!(
        """
          SELECT p.measured_at, k.low, p.low_value, p.high_value, p.low_id, p.high_id
          FROM (VALUES ('BrickVoltageMin', 'BrickVoltageMax'),
                       ('ModuleTempMin', 'ModuleTempMax')) AS k(low, high)
          CROSS JOIN LATERAL (
            SELECT lo.measured_at, lo.value AS low_value, hi.value AS high_value,
                   lo.number AS low_id, hi.number AS high_id
            FROM (SELECT measured_at, number, value FROM battery_extrema
                  WHERE car_id=$1 AND kind=k.low AND value IS NOT NULL
                  ORDER BY measured_at DESC LIMIT 10000) lo
            JOIN battery_extrema hi ON hi.car_id=$1 AND hi.measured_at=lo.measured_at
                  AND hi.kind=k.high AND hi.value>=lo.value
            ORDER BY lo.measured_at DESC LIMIT 60
          ) p
          ORDER BY p.measured_at DESC
        """,
        [car_id]
      )

    result =
      for [kind, n, at, val, other] <- rows do
        type = if kind in @voltage, do: :voltage, else: :temperature
        high? = String.ends_with?(kind, "Max")
        {lo, hi} = if high?, do: {other, val}, else: {val, other}
        stamp = utc(at)
        age = DateTime.diff(now, stamp)

        %{
          id: n,
          at: stamp,
          type: type,
          value: val,
          edge: if(high?, do: "最高", else: "最低"),
          status: if(age in -5..120, do: status(type, lo, hi), else: :stale),
          spread: spread(type, lo, hi)
        }
      end

    for {type, [low, _]} <- [voltage: @voltage, temperature: @temperature], into: %{} do
      items =
        result
        |> Enum.filter(&(&1.type == type))
        |> Enum.uniq_by(& &1.id)
        |> Enum.sort_by(& &1.id)

      pairs =
        for [t, ^low, lo, hi, low_id, high_id] <- history do
          %{
            at: utc(t),
            low: lo,
            high: hi,
            low_id: low_id,
            high_id: high_id,
            spread: spread(type, lo, hi)
          }
        end

      {type,
       %{
         items: items,
         points: Enum.reverse(pairs),
         latest: List.first(pairs)
       }}
    end
  end

  defp utc(%NaiveDateTime{} = at), do: DateTime.from_naive!(at, "Etc/UTC")
  defp utc(%DateTime{} = at), do: at

  defp spread(type, lo, hi) when is_number(lo) and is_number(hi) and hi >= lo,
    do: Float.round((hi - lo) * if(type == :voltage, do: 1000.0, else: 1.0), 2)

  defp spread(_, _, _), do: nil

  def status(type, lo, hi) do
    case spread(type, lo, hi) do
      nil -> :partial
      d when type == :voltage and d >= 80 -> :red
      d when type == :voltage and d >= 30 -> :yellow
      _ when type == :voltage -> :green
      d when d >= 10 or hi >= 55 -> :red
      d when d >= 5 or hi >= 45 -> :yellow
      _ -> :green
    end
  end
end
