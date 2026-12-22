defmodule TeslaMate.SleepProfile do
  @moduledoc """
  Observed vehicle-state intervals. A transition describes the log and
  cannot identify which service or person woke the vehicle.
  """

  @day 86_400
  @zone "Asia/Shanghai"

  def build(states, activities, days, now, samples \\ []) when days in [1, 3, 7, 30] do
    finish = DateTime.to_unix(now)
    start = finish - days * @day

    {periods, cursor, _} =
      states
      |> Enum.sort_by(& &1.start_date, DateTime)
      |> Enum.reduce({[], start, nil}, fn row, {periods, cursor, prior} = acc ->
        original = DateTime.to_unix(row.start_date)
        left = max(cursor, original)
        right = min(finish, DateTime.to_unix(row.end_date || now))

        cond do
          right == start and original < start ->
            {periods, start, row.state}

          right <= left ->
            acc

          true ->
            gap = left > cursor
            periods = if gap, do: [period(cursor, left, :unknown) | periods], else: periods
            entry = period(left, right, row.state)
            wake = prior == :asleep and row.state == :online and not gap and original == left

            entry = %{
              entry
              | wake?: wake,
                open?: is_nil(row.end_date),
                clipped?: original < start
            }

            {[entry | periods], right, row.state}
        end
      end)

    periods = if cursor < finish, do: [period(cursor, finish, :unknown) | periods], else: periods
    episodes = periods |> Enum.reverse() |> fill_gaps(samples, finish) |> annotate(activities)

    totals =
      Enum.reduce(episodes, %{online: 0, asleep: 0, offline: 0, unknown: 0}, fn p, sums ->
        Map.update!(sums, p.state, &(&1 + p.seconds))
      end)

    wakes = Enum.filter(episodes, & &1.wake?)
    observed = days * @day - totals.unknown

    %{
      start_date: DateTime.from_unix!(start),
      end_date: DateTime.from_unix!(finish),
      totals: totals,
      coverage: observed / (days * @day),
      sleep_ratio: if(observed > 0, do: totals.asleep / observed),
      longest:
        episodes
        |> Enum.filter(&(&1.state == :asleep))
        |> Enum.map(& &1.seconds)
        |> Enum.max(fn -> 0 end),
      wake_count: length(wakes),
      short_count: Enum.count(wakes, &(&1.seconds <= 300 and not &1.open?)),
      activity_count: Enum.count(wakes, &(&1.activity != [])),
      episodes: Enum.reverse(episodes),
      timeline: timeline(episodes, start, finish)
    }
  end

  @doc """
  Compare measured battery percentages across adjacent drives only. Never
  infer consumed kWh or the cause of a change from rounded percentages.
  Both endpoints must be close to their event and have matching odometers.
  """
  def parking(drives, charges, profile) do
    pairs =
      for [before, after_drive] <- Enum.chunk_every(drives, 2, 1, :discard),
          %DateTime{} = left <- [before.end_date],
          a = before.last,
          right = after_drive.start_date,
          b = after_drive.first,
          DateTime.compare(left, profile.start_date) != :lt,
          seconds = DateTime.diff(right, left),
          seconds >= 3600,
          valid_endpoint?(a, left) and valid_endpoint?(b, right),
          abs(b.odometer - a.odometer) <= 0.5,
          not during_charge?(charges, left, right) do
        start = DateTime.to_unix(left)
        finish = DateTime.to_unix(right)
        observations = Enum.filter(profile.episodes, &(&1.start < finish and &1.finish > start))
        unknown = Enum.filter(observations, &(&1.state == :unknown))
        missing = Enum.reduce(unknown, 0, &(min(finish, &1.finish) - max(start, &1.start) + &2))

        %{
          from: before.id,
          to: after_drive.id,
          start: start,
          finish: finish,
          seconds: seconds,
          previous: a.battery_level,
          next: b.battery_level,
          change: b.battery_level - a.battery_level,
          wakes: Enum.count(observations, &(&1.wake? and &1.start >= start)),
          coverage: max(0, 1 - missing / (finish - start))
        }
      end

    %{
      rows: Enum.reverse(pairs),
      falling: Enum.count(pairs, &(&1.change < 0)),
      rising: Enum.count(pairs, &(&1.change > 0))
    }
  end

  defp valid_endpoint?(%{date: %DateTime{} = date, battery_level: soc, odometer: km}, edge),
    do: soc in 0..100 and is_number(km) and km > 0 and abs(DateTime.diff(date, edge)) <= 300

  defp valid_endpoint?(_, _), do: false

  defp during_charge?(charges, left, right) do
    Enum.any?(charges, fn {start, finish} ->
      DateTime.before?(start, right) and (is_nil(finish) or DateTime.after?(finish, left))
    end)
  end

  defp period(start, finish, state) do
    %{
      start: start,
      finish: finish,
      seconds: finish - start,
      state: state,
      wake?: false,
      open?: false,
      clipped?: false,
      cloud?: false,
      activity: []
    }
  end

  # Collector records are primary. Cloud observations may only occupy
  # uncovered spans. Never bridge an outage or count a source change as
  # a second wake-up. Both inputs are ordered and non-overlapping.
  defp fill_gaps(periods, [], _), do: periods

  defp fill_gaps(periods, samples, finish) do
    samples =
      Enum.map(samples, fn row ->
        period(DateTime.to_unix(row.start_date), DateTime.to_unix(row.end_date), row.state)
      end)

    {result, _} =
      Enum.flat_map_reduce(periods, samples, fn
        %{state: :unknown} = gap, remaining ->
          remaining = Enum.drop_while(remaining, &(&1.finish <= gap.start))
          spans = Enum.take_while(remaining, &(&1.start < gap.finish))

          {parts, cursor} =
            Enum.reduce(spans, {[], gap.start}, fn span, {parts, cursor} ->
              left = max(cursor, span.start)
              right = min(gap.finish, span.finish)

              if right > left do
                parts =
                  if left > cursor, do: [period(cursor, left, :unknown) | parts], else: parts

                part = %{
                  period(left, right, span.state)
                  | cloud?: true,
                    open?: right == finish,
                    clipped?: left > span.start
                }

                {[part | parts], right}
              else
                {parts, cursor}
              end
            end)

          parts =
            if cursor < gap.finish,
              do: [period(cursor, gap.finish, :unknown) | parts],
              else: parts

          {Enum.reverse(parts), remaining}

        row, remaining ->
          {[row], remaining}
      end)

    result
    |> Enum.reduce([], fn
      %{state: state} = row, [%{state: state} = last | rest] ->
        [
          %{
            last
            | finish: row.finish,
              seconds: last.seconds + row.seconds,
              open?: row.open?,
              cloud?: row.cloud? or last.cloud?
          }
          | rest
        ]

      %{state: :online} = row, [%{state: :asleep} | _] = acc ->
        [%{row | wake?: true} | acc]

      row, acc ->
        [row | acc]
    end)
    |> Enum.reverse()
  end

  # Compare half-open intervals. Only record that an event overlaps, never
  # infer its cause. Discard finished activities as the time window advances.
  defp annotate(periods, activities) do
    events =
      activities
      |> Enum.map(fn {kind, from, to} ->
        {kind, DateTime.to_unix(from), to && DateTime.to_unix(to)}
      end)
      |> Enum.sort_by(&elem(&1, 1))

    {result, _} =
      Enum.map_reduce(periods, events, fn period, events ->
        events = Enum.drop_while(events, fn {_, _, to} -> to && to <= period.start end)

        activity =
          if period.state == :online do
            events
            |> Enum.take_while(fn {_, from, _} -> from < period.finish end)
            |> Enum.filter(fn {_, _, to} -> is_nil(to) or to > period.start end)
            |> Enum.map(&elem(&1, 0))
            |> Enum.uniq()
          else
            []
          end

        {%{period | activity: activity}, events}
      end)

    result
  end

  defp timeline(periods, start, finish) do
    first_day = local_date(start)
    last_day = local_date(finish - 1)

    Date.range(first_day, last_day)
    |> Enum.map(fn day ->
      midnight = DateTime.new!(day, ~T[00:00:00], @zone) |> DateTime.to_unix()

      segments =
        for p <- periods, p.start < midnight + @day and p.finish > midnight do
          left = max(p.start - midnight, 0)
          right = min(p.finish - midnight, @day)
          %{period: p, left: left / @day * 100, width: (right - left) / @day * 100}
        end

      %{date: day, segments: segments}
    end)
  end

  defp local_date(time) do
    DateTime.from_unix!(time) |> DateTime.shift_zone!(@zone) |> DateTime.to_date()
  end
end
