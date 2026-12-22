defmodule TeslaMate.SleepRangeTest do
  use ExUnit.Case, async: true
  alias TeslaMate.SleepRange

  @now ~U[2026-01-01 16:16:20.000010Z]

  test "calendar inputs include the complete last Beijing day and cross years" do
    request = %{"from" => "2025-11-29", "to" => "2026-01-01"}
    range = SleepRange.resolve(request, @now)
    assert range.historical?
    assert range.start_date == ~U[2025-11-28 16:00:00Z]
    assert range.end_date == ~U[2026-01-01 16:00:00Z]
    assert range.days == 34
    assert is_nil(range.preset)
    assert SleepRange.params(range) == request
  end

  test "today ends at the requested instant, even at Beijing midnight" do
    request = %{"from" => "2026-01-02", "to" => "2026-01-02"}
    range = SleepRange.resolve(request, @now)
    refute range.historical?
    assert range.start_date == ~U[2026-01-01 16:00:00Z]
    assert range.end_date == @now
    assert range.days == 1

    midnight = SleepRange.resolve(request, range.start_date)
    assert midnight.end_date == midnight.start_date
    assert is_nil(midnight.error)
  end

  test "old links and longer presets are rolling ranges, not calendar dates" do
    for days <- [1, 3, 7, 30, 90, 180, 365] do
      range = SleepRange.resolve(to_string(days), @now)
      assert range.days == days
      assert range.preset == days
      assert DateTime.diff(@now, range.start_date) == 86_400 * days
      assert range.to == ~D[2026-01-02]
      assert SleepRange.params(range) == days
      refute range.historical?
    end

    for value <- [nil, "123", "0", ["90"], %{}, "-1", 1_000_000] do
      assert SleepRange.resolve(value, @now).preset == 1
    end

    assert SleepRange.resolve(1, ~U[2026-01-01 16:00:00Z]).to == ~D[2026-01-01]
  end

  test "invalid date parameters cannot create a reversed, future or unbounded window" do
    for dates <- [
          %{"from" => "2025-01-01"},
          %{"to" => "2025-02-01"},
          %{"from" => %{"id" => "2024-01-01"}, "to" => "2025-01-01"},
          %{"from" => "0001-01-01", "to" => "2026-01-01"},
          %{"from" => "2025-02-29", "to" => "2025-03-01"},
          %{"from" => "2025-04-01", "to" => "2025-03-01"},
          %{"from" => "2024-10-10", "to" => "2026-01-03"}
        ] do
      range = SleepRange.resolve(dates, @now)
      assert range.error
      assert range.preset == 1
      assert DateTime.diff(range.end_date, range.start_date) == 86_400
    end
  end

  test "month menu reaches the earliest recorded month and handles leap days and partial months" do
    today = ~D[2026-01-02]
    assert SleepRange.month("2024-02", today) == %{"from" => "2024-02-01", "to" => "2024-02-29"}
    assert SleepRange.month("2026-01", today) == %{"from" => "2026-01-01", "to" => "2026-01-02"}

    for invalid <- ["2026-02", "2024-13", "2024-2", nil, %{}] do
      assert is_nil(SleepRange.month(invalid, today))
    end

    months = SleepRange.months(today, ~D[2023-11-30], ~D[2025-02-02])
    assert hd(months) == {"2026-01", "2026 年 1 月"}
    assert List.last(months) == {"2023-11", "2023 年 11 月"}
    assert length(months) == 27
  end
end
