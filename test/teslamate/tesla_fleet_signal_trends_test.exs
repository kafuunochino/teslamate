defmodule TeslaMate.TeslaFleet.SignalTrendsTest do
  use TeslaMate.DataCase
  alias TeslaMate.Log
  alias TeslaMate.Log.Position
  alias TeslaMate.TeslaFleet.{Cells, SignalTrends}

  @now ~U[2026-12-22 16:18:00.000000Z]
  @midnight ~U[2026-12-21 16:00:00.000000Z]
  @dates %{"from" => "2026-12-22", "to" => "2026-12-22"}

  setup do
    id = System.unique_integer([:positive])
    {:ok, car} = Log.create_car(%{eid: id, vid: id, vin: "TREND#{id}", model: "3"})
    %{car: car}
  end

  defp position(car, date, attrs) do
    %Position{
      car_id: car.id,
      date: date,
      latitude: Decimal.new("31.223344"),
      longitude: Decimal.new("118.551122")
    }
    |> struct!(attrs)
    |> Repo.insert!()
  end

  test "Beijing date boundaries include midnight, deduplicate, prefer telemetry and preserve zero",
       %{car: car} do
    position(car, @midnight, inside_temp: Decimal.new(20))
    position(car, @midnight, inside_temp: Decimal.new(21))
    position(car, DateTime.add(@midnight, 65), inside_temp: Decimal.new(-8))
    position(car, DateTime.add(@midnight, 65), inside_temp: Decimal.new(-7))

    for {dt, value} <- [{-1, 43}, {0, 0}, {0, 28}, {120, 12}, {86400, 99}] do
      SignalTrends.record(car.id, "InsideTemp", value, DateTime.add(@midnight, dt))
    end

    SignalTrends.record(car.id, "ChargerVoltage", 220, @midnight)
    r = SignalTrends.history(car.id, @dates, :battery, @now)
    assert r.range.historical?
    assert r.range.start_date == DateTime.truncate(@midnight, :second)
    assert DateTime.diff(r.range.end_date, r.range.start_date) == 86400
    assert r.series.inside_temp.count == 3

    assert [%{value: +0.0, source: :telemetry}, %{value: -7.0, source: :record}, %{value: 12.0}] =
             r.series.inside_temp.points

    assert r.series.pack_voltage.count == 0
    assert r.series.pack_voltage.low == nil

    assert SignalTrends.history(car.id + 1, @dates, :battery, @now).series.inside_temp.points ==
             []

    assert SignalTrends.refresh(car.id, r, %{}, %{inside_temp: :changed}, @now) == r
  end

  test "actual extrema keep independent times and line gaps", %{car: car} do
    a = DateTime.add(@now, -1200)
    b = DateTime.add(a, 300, :microsecond)
    Cells.record(car.id, "ModuleTempMin", 11.5, a)
    Cells.record(car.id, "NumModuleTempMax", 6, a)
    Cells.record(car.id, "ModuleTempMax", 12.0, b)
    Cells.record(car.id, "ModuleTempMax", 12.5, DateTime.add(@now, -3))

    for {offset, value} <- [{0, 389.5}, {15, nil}, {19, 390}, {700, 391}] do
      SignalTrends.record(car.id, "PackVoltage", value, DateTime.add(a, offset))
    end

    r = SignalTrends.history(car.id, %{"span" => "1h"}, :battery, @now)
    assert [%{period: ^a}] = r.series.module_temp_min.points
    assert [%{period: ^b, segment: 0}, %{segment: 1}] = r.series.module_temp_max.points
    assert [%{segment: 0}, %{segment: 1}, %{segment: 2}] = r.series.pack_voltage.points
    assert r.series.pack_voltage.high.value == 391.0
  end

  test "an invalid module temperature interrupts a series, while an unpaired module number does not",
       %{car: car} do
    for {delta, field, value} <- [
          {-90, "ModuleTempMin", 10},
          {-88, "NumModuleTempMin", 2},
          {-76, "ModuleTempMin", 10.5},
          {-50, "ModuleTempMin", nil},
          {-50, "NumModuleTempMin", 2},
          {-18, "ModuleTempMin", 11}
        ],
        do: Cells.record(car.id, field, value, DateTime.add(@now, delta))

    result = SignalTrends.history(car.id, %{}, :battery, @now)
    assert [%{segment: 0}, %{segment: 0}, %{segment: 1}] = result.series.module_temp_min.points
  end

  test "dense reduction retains the original first, last, highest and lowest values with timestamps",
       %{car: car} do
    rows =
      for n <- 1..1700 do
        value =
          case n do
            64 -> 308.25
            866 -> 407.21
            _ -> 355.0
          end

        %{
          car_id: car.id,
          measured_at: DateTime.add(@now, n - 1800),
          field: "PackVoltage",
          value: value
        }
      end

    Repo.insert_all("fleet_battery_samples", rows, prefix: "private")
    series = SignalTrends.history(car.id, %{}, :battery, @now).series.pack_voltage
    assert series.reduced? and series.count == 1700
    assert length(series.points) <= 360
    assert hd(series.points).period == hd(rows).measured_at
    assert List.last(series.points).period == List.last(rows).measured_at
    assert series.low.value == 308.25 and series.low.period == DateTime.add(@now, -1736)
    assert series.high.value == 407.21 and series.high.period == DateTime.add(@now, -934)

    assert Enum.map(series.points, & &1.period) ==
             Enum.sort_by(series.points, & &1.period, DateTime) |> Enum.map(& &1.period)
  end

  test "partial wheel frames keep independent original values and times", %{car: car} do
    first = DateTime.add(@now, -90)
    next = DateTime.add(@now, -70)

    position(car, first,
      tpms_pressure_fl: Decimal.new("2.9"),
      tpms_pressure_rr: Decimal.new("3.1")
    )

    position(car, next, tpms_pressure_fr: Decimal.new("2.8"))
    SignalTrends.record(car.id, "TpmsPressureFl", 2.75, first)
    SignalTrends.record(car.id, "TpmsPressureRl", 0, next)
    series = SignalTrends.history(car.id, %{}, :tires, @now).series
    assert %{points: [%{value: 2.75, source: :telemetry}]} = series.fl
    assert [%{period: ^first, value: 3.1}] = series.rr.points
    assert [%{period: ^next, value: +0.0}] = series.rl.points
    assert [%{period: ^next, value: 2.8}] = series.fr.points

    assert %{
             fl: %{measured_at: ^first},
             rr: %{measured_at: ^first},
             fr: %{measured_at: ^next},
             rl: nil
           } =
             SignalTrends.latest_tires(car.id, @now)
  end

  test "invalid periods are bounded and present a clear validation error" do
    for bad <- [
          %{"from" => "2026-12-21", "to" => "2026-11-10"},
          %{"from" => "2026-12-21", "to" => "2026-12-24"},
          %{"to" => %{}}
        ] do
      r = SignalTrends.range(bad, @now)
      assert is_binary(r.error) and r.span == "24h"
    end

    for {span, duration} <- [
          {"1h", 3600},
          {"6h", 21600},
          {"24h", 86400},
          {"7d", 604_800},
          {"365d", 31_536_000},
          {"unknown", 86400}
        ] do
      r = SignalTrends.range(%{"span" => span}, @now)
      assert DateTime.diff(r.end_date, r.start_date) == duration
    end
  end
end
