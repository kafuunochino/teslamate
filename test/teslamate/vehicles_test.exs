defmodule TeslaMate.VehiclesTest do
  use TeslaMate.VehicleCase

  alias TeslaMate.Vehicles.Vehicle
  alias TeslaMate.Vehicles

  @tag :capture_log
  test "kill/0" do
    {:ok, _} = start_supervised({Vehicles, vehicles: []})
    ref = Process.monitor(Vehicles)

    assert true = Vehicles.kill()
    assert_receive {:DOWN, ^ref, :process, {Vehicles, :nonode@nohost}, :killed}

    refute_receive _
  end

  @tag :capture_log
  test "disabling a collector and re-enabling it leave other cars and the supervisor running" do
    alias TeslaMate.{Log, Settings}

    # Exercise the single-container mode. Without an activity signal the
    # test never races a legacy background fetch against the sandbox owner.
    previous = Application.fetch_env(:teslamate, :activity_only)
    Application.put_env(:teslamate, :activity_only, true)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:teslamate, :activity_only, value)
        :error -> Application.delete_env(:teslamate, :activity_only)
      end
    end)

    {:ok, first} = Log.create_car(%{eid: 9101, vid: 9101, vin: "test-first"})
    {:ok, other} = Log.create_car(%{eid: 9102, vid: 9102, vin: "test-other"})
    sup = start_supervised!({Vehicles, vehicles: []})
    assert :ok = Vehicles.ensure_started(first)
    assert :ok = Vehicles.ensure_started(other)
    first_pid = Process.whereis(:"#{first.id}")
    other_pid = Process.whereis(:"#{other.id}")
    assert is_pid(first_pid) and is_pid(other_pid)

    assert {:ok, disabled} =
             Settings.update_car_settings(Settings.get_car_settings!(first), %{enabled: false})

    assert is_nil(Process.whereis(:"#{first.id}"))
    assert Process.whereis(:"#{other.id}") == other_pid
    assert {:ok, _} = Settings.update_car_settings(disabled, %{enabled: true})
    assert is_pid(Process.whereis(:"#{first.id}"))
    assert Process.whereis(:"#{first.id}") != first_pid
    assert Process.whereis(:"#{other.id}") == other_pid
    assert Process.whereis(Vehicles) == sup
  end

  test "restart/0" do
    now_ts = DateTime.utc_now() |> DateTime.to_unix(:millisecond)

    {:ok, _pid} =
      start_supervised(
        {ApiMock, name: :api_vehicle, events: [{:ok, online_event(now_ts)}], pid: self()}
      )

    {:ok, _pid} =
      start_supervised(
        {Vehicles,
         vehicle: VehicleMock,
         vehicles: [
           %TeslaApi.Vehicle{
             display_name: "foo",
             id: 424_242,
             vehicle_id: 4040,
             vin: "zzzzzzz"
           }
         ]}
      )

    assert_receive {ApiMock, {:stream, 4040, _}}

    ref = Process.monitor(Vehicles)

    assert :ok = Vehicles.restart()
    assert_receive {:DOWN, ^ref, :process, {Vehicles, :nonode@nohost}, :normal}
    assert_receive {ApiMock, {:stream, 4040, _}}

    refute_receive _
  end

  describe "uses fallback vehicles" do
    alias TeslaMate.Settings.CarSettings
    alias TeslaMate.{Log, Api}
    alias TeslaMate.Log.Car

    import Mock

    @tag :capture_log
    test "empty list" do
      {:ok, %Car{id: id}} =
        %Car{settings: %CarSettings{}}
        |> Car.changeset(%{vid: 333_333, eid: 2_222_222, vin: "1234"})
        |> Log.create_or_update_car()

      with_mock Api, list_vehicles: fn -> {:ok, []} end do
        now_ts = DateTime.utc_now() |> DateTime.to_unix(:millisecond)

        {:ok, _pid} =
          start_supervised(
            {ApiMock, name: :api_vehicle, events: [{:ok, online_event(now_ts)}], pid: self()}
          )

        {:ok, _pid} = start_supervised({Vehicles, vehicle: VehicleMock})

        assert true = Vehicle.healthy?(id)
      end
    end

    @tag :capture_log
    test "not signed in" do
      {:ok, %Car{id: id}} =
        %Car{settings: %CarSettings{}}
        |> Car.changeset(%{vid: 333_333, eid: 2_222_222, vin: "1234"})
        |> Log.create_or_update_car()

      now_ts = DateTime.utc_now() |> DateTime.to_unix(:millisecond)

      with_mock Api, list_vehicles: fn -> {:error, :not_signed_in} end do
        {:ok, _pid} =
          start_supervised(
            {ApiMock, name: :api_vehicle, events: [{:ok, online_event(now_ts)}], pid: self()}
          )

        start_supervised!({Vehicles, vehicle: VehicleMock})

        assert true = Vehicle.healthy?(id)
      end
    end
  end

  describe "isolated vehicle discovery" do
    alias TeslaMate.{Api, Log}
    import Mock

    test "a matching VIN updates only changed IDs and keeps the saved name and settings" do
      {:ok, first} = Log.create_car(%{eid: 2911, vid: 2912, vin: "car-a", name: "紫苏"})
      {:ok, other} = Log.create_car(%{eid: 2921, vid: 2922, vin: "car-b"})
      candidate = %TeslaApi.Vehicle{vin: first.vin, id: 2931, vehicle_id: 2932}

      with_mock Api, list_vehicles: fn -> {:ok, [candidate]} end do
        assert {:ok, updated} = Vehicles.rediscover(first)
        assert updated.id == first.id and updated.name == "紫苏"
        assert updated.eid == 2931 and updated.vid == 2932
        assert updated.settings.id == first.settings_id
        assert {:error, :unavailable} = Vehicles.rediscover(other)
        assert Log.get_car!(other.id).eid == other.eid
        assert {:error, :unavailable} = Vehicles.rediscover(updated)
      end
    end

    test "legacy placeholder is matched by VID, without erasing saved names or replacing a real VIN" do
      {:ok, old} = Log.create_car(%{eid: 191, vid: 192, vin: "temporary", name: "山岚"})
      {:ok, _} = Log.update_car(old, %{vin: "__legacy_null_vin__:#{old.id}"})
      vehicle = %TeslaApi.Vehicle{vin: "real-history", id: 198, vehicle_id: 192}
      assert %{id: id, name: "山岚", vin: "real-history"} = Vehicles.create_or_update!(vehicle)
      assert id == old.id

      conflict = %{vehicle | vin: "different-vin"}
      assert {:ok, {_, []}} = Vehicles.init(vehicles: [conflict, %{vehicle | vin: nil}])
      assert Log.get_car!(id).vin == "real-history"
    end
  end

  describe "car settings" do
    alias TeslaMate.Settings.CarSettings
    alias TeslaApi.Vehicle.State.VehicleConfig
    alias TeslaMate.{Log, Repo}
    alias TeslaMate.Vehicles.Vehicle.Summary

    import Ecto.Query

    @tag :capture_log
    test "lowers the suspend min for vehicles with modern MCU" do
      now_ts = DateTime.utc_now() |> DateTime.to_unix(:millisecond)

      {:ok, _pid} =
        start_supervised(
          {ApiMock, name: :api_vehicle, events: [{:ok, online_event(now_ts)}], pid: self()}
        )

      {:ok, _pid} =
        start_supervised({Vehicles,
         vehicle: VehicleMock,
         vehicles: [
           %TeslaApi.Vehicle{
             display_name: "S LR",
             id: 999_001,
             vehicle_id: 999_001,
             vin: "999001",
             vehicle_config: %VehicleConfig{car_type: "models2", trim_badging: nil}
           },
           %TeslaApi.Vehicle{
             display_name: "3 AWD",
             id: 999_003,
             vehicle_id: 999_003,
             vin: "999003",
             vehicle_config: %VehicleConfig{car_type: "model3", trim_badging: nil}
           },
           %TeslaApi.Vehicle{
             display_name: "X LR",
             id: 999_002,
             vehicle_id: 999_002,
             vin: "999002",
             vehicle_config: %VehicleConfig{car_type: "tamarind", trim_badging: "P100D"}
           },
           %TeslaApi.Vehicle{
             display_name: "Y",
             id: 999_004,
             vehicle_id: 999_004,
             vin: "999004",
             vehicle_config: %VehicleConfig{car_type: "modely", trim_badging: nil}
           },
           # ---------------------------------------------------------------------
           %TeslaApi.Vehicle{
             display_name: "S",
             id: 999_005,
             vehicle_id: 999_005,
             vin: "999005",
             vehicle_config: %VehicleConfig{car_type: "models", trim_badging: "p100d"}
           },
           %TeslaApi.Vehicle{
             display_name: "X",
             id: 999_006,
             vehicle_id: 999_006,
             vin: "999006",
             vehicle_config: %VehicleConfig{car_type: "modelx", trim_badging: "p100d"}
           },
           # ---------------------------------------------------------------------
           %TeslaApi.Vehicle{
             display_name: "asleep",
             id: 999_007,
             vehicle_id: 999_007,
             vin: "999007",
             vehicle_config: nil
           }
         ]})

      assert [s, e, x, y | rest] =
               from(c in Log.Car, preload: :settings, order_by: :id)
               |> Repo.all()

      assert_suspend_min(s, 12)
      assert_suspend_min(e, 12)
      assert_suspend_min(x, 12)
      assert_suspend_min(y, 12)
      # ---------------------------------
      assert [s, x | rest] = rest
      assert_suspend_min(s, 21)
      assert_suspend_min(x, 21)
      # ---------------------------------
      assert [asleep] = rest
      assert_suspend_min(asleep, 21)
    end

    defp assert_suspend_min(car, suspend_min) do
      assert car.settings.suspend_min == suspend_min

      assert %Summary{car: %Log.Car{settings: %CarSettings{suspend_min: ^suspend_min}}} =
               Vehicle.summary(car.id)
    end
  end
end
