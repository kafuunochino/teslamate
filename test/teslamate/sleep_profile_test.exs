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
