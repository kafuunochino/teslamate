defmodule TeslaMate.SampleSeriesTest do
  use ExUnit.Case, async: true

  alias TeslaMate.SampleSeries
  alias TeslaMateWeb.LineChart
  @origin ~U[2026-01-01 00:00:00.000000Z]

  test "keeps extrema, endpoints, coordinates and temporal order with bounded output" do
    samples =
      for t <- 0..30_000 do
        %{
          date: DateTime.add(@origin, t),
          speed: Map.get(%{1508 => 141, 1511 => 0}, t, 60),
          latitude: 22,
          longitude: 114
        }
      end

    rows = SampleSeries.build(samples, :speed, 120)
    assert length(rows) <= 384
    assert hd(rows).period == @origin
    assert List.last(rows).period == DateTime.add(@origin, 30_000)
    assert Enum.map(rows, & &1.value) |> Enum.min_max() == {0, 141}
    assert Enum.sort_by(rows, & &1.period, DateTime) == rows
    assert Enum.all?(rows, &(&1.latitude == 22 and &1.longitude == 114))
    assert length(Enum.uniq_by(rows, & &1.segment)) == 1
  end

  test "a missing measurement and a long gap each start a new line, even after reduction" do
    samples =
      for t <- 0..1100 do
        %{
          date: DateTime.add(@origin, if(t > 560, do: t + 300, else: t)),
          power: if(t != 359, do: Decimal.new(t))
        }
      end

    rows = SampleSeries.build(samples, :power, 120)
    assert length(Enum.uniq_by(rows, & &1.segment)) == 3
    chart = LineChart.geometry(rows, 86_400, true)
    assert length(Regex.scan(~r/M/, chart.path)) == 3
    assert List.last(chart.ticks) == 0
    assert SampleSeries.build(samples, :speed, 120) == []
  end
end
