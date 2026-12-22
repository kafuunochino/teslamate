defmodule TeslaMate.Vehicles.ActivityWindowTest do
  use ExUnit.Case, async: true
  alias TeslaMate.Vehicles.ActivityWindow, as: Window
  alias TeslaApi.Vehicle
  alias TeslaApi.Vehicle.State.{Charge, Drive}

  @start ~U[2026-12-21 01:00:00.000Z]
  defp at(seconds), do: DateTime.add(@start, seconds)
  defp observe(window, event, sec), do: Window.observe(window, event, at(sec), at(sec))

  test "standby, reconnects, parked and idle samples never start polling" do
    w = Window.new(@start)

    for {field, value} <- [
          {"Gear", "ShiftStateP"},
          {"VehicleSpeed", 0},
          {"PackCurrent", 0},
          {"ACChargingPower", 0},
          {"BMSState", "BMSStateStandby"},
          {"Locked", false},
          {"DetailedChargeState", "DetailedChargeStateDisconnected"},
          {"VehicleState", "online"},
          {"SentryMode", true},
          {"DriverSeatOccupied", false}
        ] do
      refute Window.open?(observe(w, Window.event(field, value), 1), at(1))
    end

    refute Window.open?(Window.observe(w, :drive, at(-1), at(2)), at(2))
    refute Window.open?(Window.observe(w, :drive, at(2), at(33)), at(33))
    refute Window.open?(Window.observe(w, :drive, at(10), at(2)), at(2))
  end

  test "one post-stop minute, with no extension for repeated stationary data" do
    w = Window.new(@start) |> observe(:drive, 1) |> observe(:drive, 56) |> observe(:park, 70)
    assert w.activity == :tail
    assert w.deadline == at(130)
    w = w |> observe(:park, 75) |> observe(:stopped, 80) |> observe(:occupied, 96)
    assert Window.open?(w, at(129))
    refute Window.open?(w, at(130))
    refute Window.open?(observe(w, :park, 131), at(131))
    assert Window.open?(observe(w, :drive, 135), at(136))
  end

  test "immediate cutoff for sleep or disconnection, even within a drive or tail" do
    for stop <- [:rest, :disconnected], begin <- [:drive, :charge, :occupied] do
      w = Window.new(@start) |> observe(begin, 2) |> observe(stop, 5)
      refute Window.open?(w, at(5))
      refute Window.open?(Window.observe(w, begin, at(4), at(6)), at(7))
      assert Window.open?(observe(w, begin, 6), at(6))

      refute Window.open?(
               w |> observe(begin, 7) |> observe(:stopped, 10) |> observe(stop, 12),
               at(12)
             )
    end
  end

  test "a second-precision stop takes precedence even over out-of-order activity" do
    active_at = DateTime.add(at(2), 568, :millisecond)
    w = Window.observe(Window.new(@start), :drive, active_at, at(3))
    assert Window.open?(w, at(3))
    assert w == Window.observe(w, :disconnected, at(1), at(3))

    for stop <- [:rest, :disconnected] do
      closed = Window.observe(w, stop, at(2), at(3))
      refute Window.open?(closed, at(3))
      assert closed == Window.observe(closed, :drive, active_at, at(3))
      assert Window.open?(observe(closed, :drive, 4), at(4))
    end
  end

  test "a parked car can charge and an unplugged car can drive" do
    w = Window.new(@start) |> observe(:charge, 3) |> observe(:park, 4)
    assert w.activity == :charge
    assert observe(w, :unplug, 10).deadline == at(70)
    assert w |> observe(:drive, 11) |> observe(:unplug, 12) |> Map.fetch!(:activity) == :drive
    assert Window.event("DriverSeatOccupied", true) == :occupied
    assert Window.event("Gear", "ShiftStateD") == :drive
    assert Window.event("DCChargingPower", 0.2) == :charge
    assert Window.interval(%{polling_interval: 300}) == 45
    assert Window.interval(%{polling_interval: 0}) == 15
  end

  test "automatic driving, charging and tail cadence uses seconds and honors slower settings" do
    auto = %{polling_interval: 0}
    assert Window.interval(auto, :drive) == 5
    assert Window.interval(auto, :charge) == 15
    assert Window.interval(auto, :tail) == 15
    assert Window.interval(%{polling_interval: 5}, :charge) == 15
    assert Window.interval(%{polling_interval: 30}, :drive) == 30
    assert Window.interval(%{polling_interval: 120}, :tail) == 45
  end

  test "only fresh, complete snapshots can continue an already open window" do
    fresh = fn s ->
      ts = DateTime.to_unix(at(s), :millisecond)

      %Vehicle{
        state: "online",
        drive_state: %Drive{timestamp: ts, shift_state: "D"},
        charge_state: %Charge{timestamp: ts, charging_state: "Disconnected"}
      }
    end

    w = Window.new(@start)
    assert :stop = Window.snapshot(w, fresh.(5), at(5))
    w = observe(w, :drive, 1)
    assert :stop = Window.snapshot(w, fresh.(0), at(40))
    assert :stop = Window.snapshot(w, %{fresh.(7) | state: "asleep"}, at(7))
    assert {:ok, w} = Window.snapshot(w, fresh.(55), at(57))
    assert w.deadline == at(115)

    assert {:ok, w} =
             Window.snapshot(
               w,
               put_in(fresh.(60), [Access.key(:drive_state), Access.key(:shift_state)], "P"),
               at(61)
             )

    assert w.deadline == at(120)

    assert {:ok, w} =
             Window.snapshot(
               w,
               put_in(fresh.(85), [Access.key(:drive_state), Access.key(:shift_state)], "P"),
               at(86)
             )

    assert w.deadline == at(120)
    assert :stop = Window.snapshot(w, fresh.(122), at(122))
  end
end
