defmodule TeslaMate.SleepProfile do
  @moduledoc """
  Observed vehicle-state intervals. A transition describes the log and
  cannot identify which service or person woke the vehicle.
  """

  @day 86_400
  @zone "Asia/Shanghai"

  def build(states, activities, days, now) when days in [1, 3, 7, 30] do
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
    episodes = periods |> Enum.reverse() |> annotate(activities)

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

  defp period(start, finish, state) do
    %{
      start: start,
      finish: finish,
      seconds: finish - start,
      state: state,
      wake?: false,
      open?: false,
      clipped?: false,
      activity: []
    }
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
