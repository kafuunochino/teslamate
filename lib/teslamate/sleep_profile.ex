defmodule TeslaMate.SleepProfile do
  @moduledoc """
  Observed vehicle-state intervals. A transition describes the log and
  cannot identify which service or person woke the vehicle.
  """

  alias TeslaMate.SleepRange

  @day 86_400

  def build(states, activities, days, now, samples \\ [])
      when days in [1, 3, 7, 30, 90, 180, 365] do
    between(states, activities, DateTime.add(now, -days, :day), now, samples)
  end

  def between(states, activities, since, until, samples \\ []) do
    finish = DateTime.to_unix(until)
    start = DateTime.to_unix(since)
    seconds = finish - start

    {periods, cursor, _} =
      states
      |> Enum.sort_by(& &1.start_date, DateTime)
      |> Enum.reduce({[], start, nil}, fn row, {periods, cursor, prior} = acc ->
        original = DateTime.to_unix(row.start_date)
        left = max(cursor, original)
        right = min(finish, DateTime.to_unix(row.end_date || until))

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
                continues?: not is_nil(row.end_date) and DateTime.after?(row.end_date, until),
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
    observed = seconds - totals.unknown

    %{
      start_date: since,
      end_date: until,
      totals: totals,
      coverage: if(seconds > 0, do: observed / seconds, else: 0.0),
      sleep_ratio: if(observed > 0, do: totals.asleep / observed),
      longest:
        episodes
        |> Enum.filter(&(&1.state == :asleep))
        |> Enum.map(& &1.seconds)
        |> Enum.max(fn -> 0 end),
      wake_count: length(wakes),
      short_count: Enum.count(wakes, &short_wake?/1),
      activity_count: Enum.count(wakes, &(&1.activity != [])),
      episodes: Enum.reverse(episodes),
      timeline: timeline(episodes, start, finish)
    }
  end

  def short_wake?(period),
    do: period.wake? and period.seconds <= 300 and not period.open? and not period.continues?

  @doc "Keep the full range in the totals and draw at most one calendar month at a time."
  def panel(timeline, _month) when length(timeline) <= 31,
    do: %{days: timeline, month: nil, months: []}

  def panel(timeline, month) do
    groups =
      timeline
      |> Enum.chunk_by(&{&1.date.year, &1.date.month})
      |> Enum.reverse()
      |> Enum.map(&{SleepRange.month_id(hd(&1).date), &1})

    {key, days} = List.keyfind(groups, month, 0, hd(groups))
    months = for {key, rows} <- groups, do: month_summary(key, rows)
    %{days: days, month: key, months: months}
  end

  defp month_summary(key, days) do
    segments = Enum.flat_map(days, & &1.segments)
    known = Enum.reject(segments, &(&1.period.state == :unknown))
    observed = Enum.reduce(known, 0, &(&1.seconds + &2))

    asleep =
      for s <- known, s.period.state == :asleep, reduce: 0 do
        total -> total + s.seconds
      end

    %{
      key: key,
      from: hd(days).date,
      to: List.last(days).date,
      sleep_ratio: if(observed > 0, do: asleep / observed),
      wakes: Enum.count(known, & &1.wake?)
    }
  end

  @doc """
  Compare measured battery percentages across adjacent drives only. Never
  infer consumed kWh or the cause of a change from rounded percentages.
  Both endpoints must be close to their event and have matching odometers.
  """
  def parking(drives, charges, profile) do
    intervals =
      for [before, after_drive] <- Enum.chunk_every(drives, 2, 1, :discard),
          %DateTime{} = left <- [before.end_date],
          a = before.last,
          right = after_drive.start_date,
          b = after_drive.first,
          DateTime.compare(left, profile.start_date) != :lt,
          DateTime.before?(right, profile.end_date),
          seconds = DateTime.diff(right, left),
          seconds >= 3600,
          valid_endpoint?(a, left) and valid_endpoint?(b, right),
          abs(b.odometer - a.odometer) <= 0.5,
          not during_charge?(charges, left, right) do
        {before.id, after_drive.id, DateTime.to_unix(left), DateTime.to_unix(right), a, b,
         seconds}
      end

    # Both lists are chronological. Skip periods that already ended rather
    # than rescanning the full history for every parked interval.
    {pairs, _} =
      Enum.map_reduce(intervals, Enum.reverse(profile.episodes), fn {from, to, start, finish, a,
                                                                     b, seconds},
                                                                    periods ->
        periods = Enum.drop_while(periods, &(&1.finish <= start))
        observations = Enum.take_while(periods, &(&1.start < finish))
        unknown = Enum.filter(observations, &(&1.state == :unknown))
        missing = Enum.reduce(unknown, 0, &(min(finish, &1.finish) - max(start, &1.start) + &2))

        {%{
           from: from,
           to: to,
           start: start,
           finish: finish,
           seconds: seconds,
           previous: a.battery_level,
           next: b.battery_level,
           change: b.battery_level - a.battery_level,
           wakes: Enum.count(observations, &(&1.wake? and &1.start >= start)),
           coverage: max(0, 1 - missing / (finish - start))
         }, periods}
      end)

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
      continues?: false,
      clipped?: false,
      cloud?: false,
      activity: []
    }
  end

  # Collector records are primary. Cloud observations may only occupy
  # uncovered spans. Never bridge an outage or count a source change as
  # a second wake-up. Both inputs are ordered and non-overlapping.
  defp fill_gaps(periods, [], _), do: merge_periods(periods, false)

  defp fill_gaps([], _, _), do: []

  defp fill_gaps([first | _] = periods, samples, finish) do
    samples =
      Enum.map(samples, fn row ->
        period(DateTime.to_unix(row.start_date), DateTime.to_unix(row.end_date), row.state)
      end)

    # The first observation may be a transition at exactly midnight. Its
    # immediate predecessor establishes the transition, never extra duration.
    asleep_before? = Enum.any?(samples, &(&1.state == :asleep and &1.finish == first.start))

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

    merge_periods(result, asleep_before?)
  end

  defp merge_periods(periods, asleep_before?) do
    periods
    |> Enum.reduce([], fn
      %{state: :online, cloud?: true, clipped?: false} = row, [] when asleep_before? ->
        [%{row | wake?: true}]

      %{state: state} = row, [%{state: state} = last | rest] ->
        [
          %{
            last
            | finish: row.finish,
              seconds: last.seconds + row.seconds,
              open?: row.open?,
              continues?: row.continues?,
              cloud?: row.cloud? or last.cloud?
          }
          | rest
        ]

      %{state: :online} = row, [%{state: :asleep} = previous | _] = acc ->
        [%{row | wake?: row.wake? or row.cloud? or previous.cloud?} | acc]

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
    last_day = local_date(max(start, finish - 1))

    {days, _} =
      Enum.map_reduce(Date.range(first_day, last_day), periods, fn day, remaining ->
        midnight = SleepRange.midnight(day) |> DateTime.to_unix()
        remaining = Enum.drop_while(remaining, &(&1.finish <= midnight))

        segments =
          for p <- Enum.take_while(remaining, &(&1.start < midnight + @day)) do
            left = max(p.start - midnight, 0)
            right = min(p.finish - midnight, @day)

            %{
              period: p,
              left: left / @day * 100,
              width: (right - left) / @day * 100,
              seconds: right - left,
              wake?: p.wake? and p.start >= midnight
            }
          end

        {%{date: day, segments: segments}, remaining}
      end)

    days
  end

  defp local_date(time) do
    DateTime.from_unix!(time) |> SleepRange.local_date()
  end
end
