defmodule TeslaMate.SleepProfileTest do
  use ExUnit.Case, async: true
  alias TeslaMate.SleepProfile

  @now ~U[2026-08-14 04:00:00Z]
  defp ago(seconds), do: DateTime.add(@now, -seconds)

  defp state(kind, start, finish) do
    %{state: kind, start_date: ago(start), end_date: finish && ago(finish)}
  end

  test "counts only contiguous sleep to online transitions and closed short periods" do
    states = [
      state(:asleep, 88_000, 4000),
      state(:online, 4000, 3700),
      state(:asleep, 3700, 3000),
      state(:online, 2900, 2800),
      state(:offline, 2800, 600),
      state(:online, 600, 500),
      state(:asleep, 500, 30),
      state(:online, 30, nil)
    ]

    activities = [{:drive, ago(4100), ago(4000)}, {:charging, ago(3750), ago(3600)}]
    profile = SleepProfile.build(states, activities, 1, @now)
    assert profile.totals == %{asleep: 83_570, online: 530, offline: 2200, unknown: 100}
    assert profile.longest == 82_400
    assert profile.wake_count == 2
    assert profile.short_count == 1
    assert profile.activity_count == 1
    assert hd(profile.episodes).open?
    assert List.last(profile.episodes).clipped?
    assert Enum.map(profile.timeline, & &1.date) == [~D[2026-08-13], ~D[2026-08-14]]

    for day <- profile.timeline do
      assert_in_delta Enum.sum(Enum.map(day.segments, & &1.width)), 50, 0.001
    end
  end

  test "does not treat missing, overlapping or future data as extra recorded time" do
    profile = SleepProfile.build([], [], 7, @now)
    assert profile.coverage == 0
    assert is_nil(profile.sleep_ratio)
    assert profile.totals.unknown == 604_800
    states = [state(:online, 110, 20), state(:asleep, 30, nil), state(:online, -10, nil)]
    profile = SleepProfile.build(states, [], 1, @now)
    assert profile.totals.online == 90
    assert profile.totals.asleep == 20
    assert profile.wake_count == 0
    assert Enum.sum(Map.values(profile.totals)) == 86_400
  end

  test "includes a transition exactly on the left boundary without extending the range" do
    states = [state(:asleep, 90_000, 86_400), state(:online, 86_400, 86_000)]
    profile = SleepProfile.build(states, [], 1, @now)
    assert profile.wake_count == 1
    assert profile.totals.asleep == 0
    assert profile.totals.online == 400
  end

  test "cloud estimates fill only gaps and merge across Beijing midnight without double counting" do
    states = [state(:online, 43300, 43200), state(:online, 43200, 43000)]

    samples = [
      state(:asleep, 44800, 43100),
      state(:online, 43100, 42900),
      state(:asleep, 42900, 42800)
    ]

    p = SleepProfile.build(states, [], 1, @now, samples)
    assert p.totals == %{unknown: 84400, online: 400, asleep: 1600, offline: 0}
    assert p.wake_count == 1
    assert p.short_count == 0
    assert [%{start: wake, seconds: 400, cloud?: true}] = Enum.filter(p.episodes, & &1.wake?)
    assert wake == DateTime.to_unix(ago(43300))

    for day <- p.timeline do
      assert_in_delta Enum.sum(Enum.map(day.segments, & &1.width)), 50, 0.001
    end
  end

  test "adjoining archive rows of one state remain a continuous period without cloud samples" do
    states = [
      state(:asleep, 5000, 4000),
      state(:asleep, 4000, 600),
      state(:online, 600, 400),
      state(:online, 400, 100)
    ]

    report = SleepProfile.build(states, [], 1, @now)
    assert report.longest == 4400
    assert report.wake_count == 1
    assert report.short_count == 0
  end

  test "clips both ends and does not count a still-running wake as a short one" do
    states = [state(:asleep, 90_000, 180), state(:online, 180, -1_000)]
    profile = SleepProfile.between(states, [], ago(86_400), @now)
    assert profile.totals == %{asleep: 86_220, online: 180, offline: 0, unknown: 0}
    assert profile.short_count == 0
    assert profile.wake_count == 1
    assert hd(profile.episodes).continues?
    refute SleepProfile.short_wake?(hd(profile.episodes))
    assert List.last(profile.episodes).clipped?

    complete =
      SleepProfile.between(
        [state(:asleep, 90_000, 180), state(:online, 180, 0)],
        [],
        ago(86_400),
        @now
      )

    assert complete.short_count == 1
  end

  test "cloud midnight transition uses only the touching sample on the left" do
    since = ~U[2024-08-31 16:00:00Z]
    until = DateTime.add(since, 1, :day)
    asleep = %{state: :asleep, start_date: DateTime.add(since, -180), end_date: since}
    online = %{state: :online, start_date: since, end_date: DateTime.add(since, 60)}
    profile = SleepProfile.between([], [], since, until, [asleep, online])
    assert profile.wake_count == 1
    assert profile.totals.asleep == 0
    assert profile.totals.online == 60
    gap = %{asleep | end_date: DateTime.add(since, -1)}
    assert SleepProfile.between([], [], since, until, [gap, online]).wake_count == 0
  end

  test "monthly totals count a wake only on its first day and retain partial months" do
    since = ~U[2023-12-30 16:00:00Z]
    midnight = ~U[2023-12-31 16:00:00Z]
    until = ~U[2024-02-01 16:00:00Z]
    wake_at = DateTime.add(midnight, -60)

    states = [
      %{state: :asleep, start_date: since, end_date: wake_at},
      %{state: :online, start_date: wake_at, end_date: DateTime.add(midnight, 120)}
    ]

    profile = SleepProfile.between(states, [], since, until)
    assert profile.wake_count == 1
    assert profile.short_count == 1
    assert length(profile.timeline) == 33
    assert profile.totals.online == 180
    panel = SleepProfile.panel(profile.timeline, "2024-01")
    assert panel.month == "2024-01"
    assert length(panel.days) == 31

    assert [
             %{key: "2024-02", sleep_ratio: nil, wakes: 0},
             %{key: "2024-01", sleep_ratio: january, wakes: 0},
             %{key: "2023-12", sleep_ratio: ratio, wakes: 1}
           ] = panel.months

    assert january == 0
    assert_in_delta ratio, 86_340 / 86_400, 0.00001
    assert SleepProfile.panel(profile.timeline, "1990-01").month == "2024-02"
    assert SleepProfile.panel(panel.days, nil).days == panel.days
  end

  test "zero elapsed seconds at midnight still presents today's date without coverage" do
    now = ~U[2025-12-31 16:00:00Z]
    profile = SleepProfile.between([], [], now, now)
    assert profile.coverage == 0
    assert is_nil(profile.sleep_ratio)
    assert [%{date: ~D[2026-01-01], segments: []}] = profile.timeline
  end

  test "both parking endpoints must be inside the selected dates" do
    profile = SleepProfile.between([], [], ago(10_000), @now)
    before = %{id: 1, end_date: ago(7200), last: sample(7200, 80, 1000)}
    after_trip = %{id: 2, start_date: @now, first: sample(0, 78, 1000)}
    assert SleepProfile.parking([before, after_trip], [], profile).rows == []

    assert [%{change: -2}] =
             SleepProfile.parking(
               [before, %{after_trip | start_date: ago(1), first: sample(1, 78, 1000)}],
               [],
               profile
             ).rows
  end

  defp sample(seconds, soc, km), do: %{date: ago(seconds), battery_level: soc, odometer: km}

  test "parking compares adjacent observed endpoints including gains, and ignores overlapping charges" do
    states = [state(:asleep, 20000, 14000), state(:online, 14000, 13000)]
    profile = SleepProfile.build(states, [], 1, @now)
    a = %{id: 1, end_date: ago(18000), last: sample(18000, 70, 5020)}

    b = %{
      id: 2,
      start_date: ago(12500),
      first: sample(12500, 68, 5020.2),
      end_date: ago(9200),
      last: sample(9200, 43, 5080)
    }

    c = %{id: 3, start_date: ago(900), first: sample(900, 44, 5080)}
    report = SleepProfile.parking([a, b, c], [], profile)
    assert report.falling == 1 and report.rising == 1

    assert [%{change: 1, coverage: coverage}, %{change: -2, wakes: 1, seconds: 5500}] =
             report.rows

    assert coverage == 0

    assert [%{change: 1}] =
             SleepProfile.parking([a, b, c], [{ago(14000), ago(13900)}], profile).rows

    assert [] = SleepProfile.parking([a, b, c], [{ago(14500), nil}], profile).rows
    assert [_, _] = SleepProfile.parking([a, b, c], [{ago(19500), ago(18000)}], profile).rows
  end

  test "parking excludes missing, delayed, moving, short and incomplete pairs" do
    profile = SleepProfile.build([], [], 1, @now)
    a = %{id: 1, end_date: ago(5000), last: sample(5000, 70, 5020)}
    b = %{id: 2, start_date: ago(500), first: sample(500, 68, 5020)}

    invalid = [
      nil,
      sample(500, nil, 5020),
      sample(500, -1, 5020),
      sample(500, 60, nil),
      sample(500, 65, 5020.8),
      sample(1000, 60, 5020)
    ]

    for first <- invalid do
      assert [] = SleepProfile.parking([a, %{b | first: first}], [], profile).rows
    end

    assert [] = SleepProfile.parking([%{a | end_date: nil}, b], [], profile).rows

    assert [] =
             SleepProfile.parking(
               [a, %{b | start_date: ago(2000), first: sample(2000, 68, 5020)}],
               [],
               profile
             ).rows
  end
end
