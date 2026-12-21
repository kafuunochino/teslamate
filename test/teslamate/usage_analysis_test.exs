defmodule TeslaMate.UsageAnalysisTest do
  use ExUnit.Case, async: true

  alias TeslaMate.UsageAnalysis
  alias TeslaMate.Log.Drive

  @time ~U[2026-09-04 16:45:00Z]

  test "weights metered distance, tracks recoveries and separates temperature and distance bands" do
    drives =
      for {i, distance, temp} <- [{1, 0.0, nil}, {2, 4.0, -5}, {3, 100.0, 10}, {4, 8.0, 30}] do
        %Drive{
          id: i,
          distance: distance,
          start_date: @time,
          duration_min: 15,
          outside_temp_avg: if(temp, do: Decimal.new(temp))
        }
      end

    readings =
      Map.new([{1, 2}, {2, -0.5}, {3, 16}, {4, nil}], fn {id, n} ->
        {id, %{energy_kwh: n, source: :fleet_battery}}
      end)

    result = UsageAnalysis.drives(drives, readings)
    assert result.energy_kwh == 17.5
    assert result.energy_count == 3
    assert result.consumption_wh_km == 15_500 / 104
    assert Enum.map(result.lengths, & &1.count) == [2, 1, 0, 0, 1]
    assert Enum.map(result.temperatures, & &1.count) == [1, 0, 1, 0, 1]
    assert Enum.at(result.temperatures, 2).consumption == 160
    assert List.last(result.temperatures).consumption == nil
    assert result.busiest.date == ~D[2026-09-05]

    assert result.heatmap |> Enum.at(5) |> hd() |> Map.take([:count, :intensity, :hour]) == %{
             count: 4,
             intensity: 5,
             hour: 0
           }
  end

  test "unknown levels and invalid samples do not dilute charge percentages" do
    sessions =
      for {a, b} <- [{nil, 101}, {10, nil}, {nil, 85}, {20, 90}] do
        %{start_battery_level: a, end_battery_level: b, start_date: @time}
      end

    stats = UsageAnalysis.charging(sessions, %{energy_added: 40})
    assert stats.start_count == 2
    assert stats.end_count == 2
    assert stats.average_start_level == 15
    assert stats.average_end_level == 87.5
    assert Decimal.equal?(stats.low_start_ratio, Decimal.new("0.5"))
    assert Decimal.equal?(stats.high_finish_ratio, Decimal.new("0.5"))
    assert Decimal.equal?(stats.night_ratio, 1)
  end

  test "empty histories carry no inferred intensity or habits" do
    drives = UsageAnalysis.drives([], %{})
    assert is_nil(drives.night_trip_ratio)
    assert is_nil(drives.short_trip_ratio)
    assert is_nil(drives.consumption_wh_km)
    assert is_nil(drives.average_speed)
    assert is_nil(drives.busiest)
    assert Enum.all?(List.flatten(drives.heatmap), &(&1.count == 0))
  end
end
