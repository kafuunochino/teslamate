defmodule TeslaMate.TeslaFleet.TrendSeries do
  @moduledoc """
  A bounded series of original readings, consumed newest first. Pairs start
  with two samples, so sparse series are lossless. When full, merge adjacent
  pairs, retaining their actual low and high points. Never interpolate across
  a missing signal or a long gap, even when a chart spans several months.
  """
  @buckets 178
  @gap_us 600_000_000
  defstruct count: 0, width: 2, pairs: [], newest: nil, oldest: nil, seen: nil, segment: 0

  # An absent wheel in an old position carries no observation. Telemetry
  # precedes positions at the same time, including an explicit invalid value.
  def add(series, _, nil, :record), do: series
  def add(%{seen: at} = series, at, _, _), do: series

  def add(series, at, nil, :telemetry),
    do: %{series | seen: at, segment: series.segment + 1}

  def add(series, at, value, source) when is_number(value) do
    segment =
      if series.seen && NaiveDateTime.diff(series.seen, at, :microsecond) > @gap_us,
        do: series.segment + 1,
        else: series.segment

    point = %{period: at, value: value, source: source, segment: segment}

    {pairs, width} =
      if series.count == series.width * @buckets do
        compacted =
          for [older, newer] <- Enum.chunk_every(series.pairs, 2),
              do: combine(older, newer)

        {compacted, series.width * 2}
      else
        {series.pairs, series.width}
      end

    pairs =
      if rem(series.count, width) == 0,
        do: [{point, point} | pairs],
        else: [combine({point, point}, hd(pairs)) | tl(pairs)]

    %{
      series
      | count: series.count + 1,
        width: width,
        pairs: pairs,
        newest: series.newest || point,
        oldest: point,
        seen: at,
        segment: segment
    }
  end

  # Equal values keep both ends of a flat stretch.
  defp combine({a, b}, {c, d}),
    do: {if(a.value <= c.value, do: a, else: c), if(b.value > d.value, do: b, else: d)}

  def finish(series) do
    points =
      [series.oldest, series.newest | Enum.flat_map(series.pairs, fn {a, b} -> [a, b] end)]
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq_by(& &1.period)
      |> Enum.sort_by(& &1.period, NaiveDateTime)
      |> Enum.map(fn point ->
        %{
          point
          | period: DateTime.from_naive!(point.period, "Etc/UTC"),
            segment: series.segment - point.segment
        }
      end)

    %{
      points: points,
      count: series.count,
      reduced?: series.count > length(points),
      low: Enum.min_by(points, & &1.value, fn -> nil end),
      high: Enum.max_by(points, & &1.value, fn -> nil end)
    }
  end
end
