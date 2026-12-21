defmodule TeslaMate.SampleSeries do
  @moduledoc """
  Reduces ordered telemetry for interactive charts. Preserve original timestamps,
  locations, extrema and gap boundaries. Never interpolate missing readings or
  send an unbounded track to the browser. Original GPX data is unaffected.
  """

  @buckets 96

  def build(rows, key, max_gap) do
    # Detect gaps *before* sampling. Otherwise reducing a long drive creates
    # gaps in perfectly continuous data and bridges genuine missing intervals.
    {_, _, samples} =
      Enum.reduce(rows, {nil, 0, []}, fn %{date: date} = row, {last, segment, acc} ->
        case numeric(Map.get(row, key)) do
          nil ->
            {nil, segment, acc}

          value ->
            segment =
              if last && DateTime.diff(date, last, :millisecond) <= max_gap * 1000,
                do: segment,
                else: segment + 1

            sample =
              Map.merge(Map.take(row, [:latitude, :longitude]), %{
                period: date,
                value: value,
                segment: segment
              })

            {date, segment, [sample | acc]}
        end
      end)

    samples |> Enum.reverse() |> reduce()
  end

  defp reduce(points) when length(points) <= @buckets * 4, do: points

  defp reduce(points) do
    size = div(length(points) + @buckets - 1, @buckets)

    points
    |> Enum.chunk_every(size)
    |> Enum.flat_map(fn bucket ->
      {low, high} = Enum.min_max_by(bucket, & &1.value)

      [hd(bucket), low, high, List.last(bucket)]
      |> Enum.uniq()
      |> Enum.sort_by(& &1.period, DateTime)
    end)
  end

  defp numeric(%Decimal{coef: coefficient} = value) when is_integer(coefficient),
    do: Decimal.to_float(value)

  defp numeric(value) when is_number(value), do: value
  defp numeric(_), do: nil
end
