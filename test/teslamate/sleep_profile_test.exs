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
end
