defmodule TeslaMate.Vehicles.Vehicle.WakeGuardTest do
  use TeslaMate.VehicleCase, async: false

  alias TeslaMate.Log.Car
  alias TeslaMate.Settings.CarSettings
  alias TeslaMate.Vehicles.Vehicle
  alias TeslaMate.Vehicles.Vehicle.Data
  alias TeslaApi.Stream

  @light %TeslaApi.Vehicle{state: "online"}
  @asleep %TeslaApi.Vehicle{state: "asleep"}

  defp data(opts \\ []) do
    %Data{
      car: %Car{id: 1, settings: %CarSettings{use_streaming_api: false, polling_interval: 5}},
      last_used: DateTime.utc_now()
    }
    |> struct!(opts)
  end

  defp response(data, result, state \\ {:asleep, 30}) do
    ref = make_ref()
    task = %Task{ref: ref, owner: self(), pid: self(), mfa: {Vehicle, :handle_event, 4}}
    Vehicle.handle_event(:info, {ref, result}, state, %{data | task: task})
  end

  defp stream(power, offset \\ 0) do
    {:stream, %Stream.Data{time: DateTime.add(DateTime.utc_now(), offset), power: power}}
  end

  for streaming <- [false, true] do
    @streaming streaming
    test "brief online on startup, streaming #{streaming}, does not request vehicle_data", %{
      test: name
    } do
      events =
        List.duplicate({:get_vehicle, {:ok, @light}}, 3) ++ [{:get_vehicle, {:ok, @asleep}}]

      :ok = start_vehicle(name, events, settings: %{use_streaming_api: @streaming})
      assert_receive {:start_state, _car, :asleep, []}, 1_000
      refute_received {:start_state, _, :online, _}
      refute_received {:insert_position, _, _}
      assert [%{outcome: :asleep, checks: 3, at: at}] = Vehicle.summary(name).wake_log
      assert is_integer(at)
    end
  end

  @tag :capture_log
  test "per-collector diagnostics group status reads and bound the history" do
    probe = data(last_response: @light)

    updated =
      Enum.reduce(1..12, probe, fn count, log ->
        {:keep_state, first, _} = response(log, {:ok, @light})
        {:keep_state, latest, _} = response(first, {:ok, @light})
        assert [%{checks: 2, outcome: :checking} | _] = latest.wake_log
        {:keep_state, done, _} = response(latest, {:ok, @asleep})
        assert length(done.wake_log) == min(count, 8)
        assert Enum.all?(done.wake_log, &(Enum.sort(Map.keys(&1)) == [:at, :checks, :outcome]))
        done
      end)

    {:keep_state, pending, _} = response(updated, {:ok, @light})
    {:keep_state, limited, _} = response(pending, {:error, :too_many_request, 30})

    assert [%{checks: 1, outcome: :rate_limited}, %{checks: 2, outcome: :asleep} | _] =
             limited.wake_log

    assert data().wake_log == []
  end

  test "startup probe reports pending and persists the first confirmed offline state", %{
    test: name
  } do
    events = [
      {:get_vehicle, {:ok, @light}},
      {:get_vehicle, {:ok, %TeslaApi.Vehicle{state: "offline"}}}
    ]

    :ok = start_vehicle(name, events, settings: %{use_streaming_api: false})
    assert_receive {:pubsub, {:broadcast, _, _, %{checking_activity: true}}}
    assert_receive {:start_state, _, :offline, []}
    assert_receive {:pubsub, {:broadcast, _, _, %{state: :offline, checking_activity: false}}}
    refute_received {:insert_position, _, _}
  end

  test "an unavailable parked snapshot re-enters status-only confirmation" do
    current = online_event(System.os_time(:millisecond))

    assert {:next_state, {:suspended, :online}, probe, actions} =
             response(data(last_response: current), {:ok, @light}, :online)

    assert is_integer(probe.online_since)
    assert probe.pre_online_check != :confirmed_real
    assert {:state_timeout, 30, :fetch} in actions
  end

  @tag :capture_log
  test "stale parked snapshots discard confirmation and return to idle checks" do
    now = System.os_time(:millisecond)
    last = online_event(now, drive_state: %{timestamp: now})
    stale = online_event(now - 1000, drive_state: %{timestamp: now - 1000})
    probe = data(last_response: last, pre_online_check: :confirmed_real, online_since: 100)

    assert {:next_state, {:suspended, :online}, parked, actions} =
             response(probe, {:ok, stale}, :online)

    assert {:state_timeout, 30, :fetch} in actions
    assert parked.last_response == last
    assert is_nil(parked.online_since)
    assert parked.pre_online_check == :idle

    for state <- [{:offline, 30}, {:asleep, 30}, {:suspended, :online}] do
      assert {:keep_state, current, actions} = response(probe, {:ok, stale}, state)
      assert {:state_timeout, 30, :fetch} in actions
      assert current.last_response == last
      assert is_nil(current.online_since)
      assert current.pre_online_check == :idle
    end
  end

  @tag :capture_log
  test "a failed detail read cannot immediately confirm activity again in zero-window mode" do
    probe = data(pre_online_check: :confirmed_real, confirmed_by: :immediate)
    result = {:error, :incomplete_vehicle_data}

    assert {:next_state, {:suspended, :online}, paused, _} = response(probe, result, :online)
    assert {:keep_state, pending, _} = response(probe, result)

    for current <- [paused, pending] do
      assert current.pre_online_check == :idle

      assert {:keep_state, _, {:state_timeout, wait, :fetch}} =
               Vehicle.handle_event(:internal, :fetch, {:asleep, 30}, current)

      assert wait > 0
    end
  end

  test "a silent stream keeps the window but cannot confirm on its own" do
    state = {:asleep, 30}
    start = System.monotonic_time(:millisecond) - 185_000
    current = data(stream_pid: self(), pre_online_check: :probing, online_since: start)

    assert {:keep_state, ^current} =
             Vehicle.handle_event(:info, {:stream, :inactive}, state, current)

    assert {:keep_state, confirmed, _} = response(current, {:ok, @light}, state)
    assert confirmed.pre_online_check == :confirmed_real
  end

  @tag :capture_log
  test "a delayed stream cannot wake a suspended car" do
    state = {:suspended, :online}

    probe =
      data(
        stream_pid: self(),
        last_response: online_event(System.os_time(:millisecond) - 180_000)
      )

    for offset <- [-130, 120] do
      assert :keep_state_and_data = Vehicle.handle_event(:info, stream(-15, offset), state, probe)
    end
  end

  test "suspend cannot bypass an auth failure, in-flight fetch or retry window" do
    from = {self(), make_ref()}

    assert {:keep_state_and_data, {:reply, ^from, {:error, :collector_unavailable}}} =
             Vehicle.handle_event(
               {:call, from},
               :suspend_logging,
               :start,
               data(awaiting_auth?: true)
             )

    task = %Task{ref: make_ref(), owner: self(), pid: self(), mfa: {Vehicle, :handle_event, 4}}

    for state <- [:online, :start] do
      assert {:keep_state_and_data, {:reply, ^from, {:error, :busy}}} =
               Vehicle.handle_event({:call, from}, :suspend_logging, state, data(task: task))
    end

    rate = data(retry_at: System.monotonic_time(:millisecond) + 60_000)

    assert {:keep_state_and_data, {:reply, ^from, {:error, :too_many_request}}} =
             Vehicle.handle_event({:call, from}, :suspend_logging, :online, rate)
  end

  test "pause and resume use only light reads when the car is going back to sleep", %{test: name} do
    now = System.system_time(:millisecond)
    snapshot = online_event(now, vehicle_state: %{locked: true, car_version: ""})
    light = %{@light | id: 0, vin: "1000"}

    events = [
      {:snapshot, {:ok, snapshot}},
      {:get_vehicle, {:ok, light}},
      {:get_vehicle, {:ok, light}},
      {:get_vehicle, {:ok, @asleep}}
    ]

    :ok =
      start_vehicle(name, events,
        settings: %{use_streaming_api: false, suspend_min: 60_000, polling_interval: 300}
      )

    assert_receive {:pubsub, {:broadcast, _, _, %{state: :online}}}
    assert :ok = Vehicle.suspend_logging(name)
    assert_receive {:pubsub, {:broadcast, _, _, %{state: :suspended}}}
    assert :ok = Vehicle.resume_logging(name)
    assert_receive {:pubsub, {:broadcast, _, _, %{checking_activity: true}}}
    assert_receive {:start_state, _, :asleep, []}
    refute_received {:pubsub, {:broadcast, _, _, %{state: :online}}}
  end

  test "a stale parked reading cannot authorize a manual pause", %{test: name} do
    events = [
      {:snapshot, {:ok, online_event(System.system_time(:millisecond) - 120_000)}},
      {:get_vehicle, {:ok, %{@light | id: 0, vin: "1000"}}},
      {:get_vehicle, {:ok, @asleep}}
    ]

    :ok =
      start_vehicle(name, events, settings: %{use_streaming_api: false, polling_interval: 300})

    assert_receive {:pubsub, {:broadcast, _, _, %{state: :online}}}
    assert {:error, :busy} = Vehicle.suspend_logging(name)
    assert :ok = Vehicle.suspend_logging(name)
    assert_receive {:start_state, _, :asleep, []}
    refute_received {:pubsub, {:broadcast, _, _, %{state: :suspended}}}
  end

  test "a failed detail request cannot loop on a light online response", %{test: name} do
    events = [
      {:get_vehicle, {:ok, @light}},
      {:get_vehicle_with_state, {:error, :vehicle_unavailable}},
      {:get_vehicle, {:ok, @light}},
      {:get_vehicle, {:ok, @asleep}}
    ]

    :ok = start_vehicle(name, events, settings: %{use_streaming_api: true})
    assert_receive {ApiMock, {:stream, _, receiver}}
    {:stream, sample} = stream(-2)
    receiver.(sample)
    assert_receive {:start_state, _, :asleep, []}, 1_000
    refute_received {:start_state, _, :online, _}
  end

  test "stale, future, nil and idle power cannot promote a probe; charging can" do
    state = {:offline, 30}
    data = data(stream_pid: self(), pre_online_check: :probing, online_since: 0)
    assert :keep_state_and_data = Vehicle.handle_event(:info, stream(1, -60), state, data)
    assert :keep_state_and_data = Vehicle.handle_event(:info, stream(1, 60), state, data)

    assert :keep_state_and_data =
             Vehicle.handle_event(:info, stream(0), state, %{data | stream_pid: nil})

    assert {:keep_state, fake} = Vehicle.handle_event(:info, stream(nil), state, data)
    assert fake.pre_online_check == :confirmed_fake
    assert {:keep_state, fake} = Vehicle.handle_event(:info, {:stream, :inactive}, state, fake)
    assert {:keep_state, checked, actions} = response(fake, {:ok, @light}, state)
    assert checked.pre_online_check == :confirmed_fake
    assert {:state_timeout, 30, :fetch} in actions

    for power <- [0, 1, 3] do
      assert :keep_state_and_data = Vehicle.handle_event(:info, stream(power), state, checked)
    end

    assert {:keep_state, confirmed, {:state_timeout, 0, :fetch}} =
             Vehicle.handle_event(:info, stream(-2), state, checked)

    assert confirmed.pre_online_check == :confirmed_real
    assert confirmed.confirmed_by == :stream
    assert :keep_state_and_data = Vehicle.handle_event(:info, stream(0), state, confirmed)
  end

  test "rechecks a continuous window and requires a new window after interruption" do
    assert {:keep_state, checking, actions} = response(data(), {:ok, @light})
    assert {:state_timeout, 30, :fetch} in actions
    assert is_integer(checking.online_since)
    assert {:keep_state, reset, _} = response(%{checking | last_response: @light}, {:ok, @asleep})
    assert is_nil(reset.online_since)
    assert {:keep_state, again, actions} = response(reset, {:ok, @light})
    refute {:state_timeout, 0, :fetch} in actions

    assert {:keep_state, confirmed, actions} =
             response(%{again | online_since: again.online_since - 180_001}, {:ok, @light})

    assert {:state_timeout, 0, :fetch} in actions
    assert confirmed.pre_online_check == :confirmed_real
    assert confirmed.confirmed_by == :window
  end

  @tag :capture_log
  test "immediate signals and manual refresh timers respect rate limits" do
    assert {:keep_state, limited, _} = response(data(), {:error, :too_many_request, 10_000})

    for trigger <- [:internal, :state_timeout] do
      assert {:keep_state, %{task: nil}, {:state_timeout, wait, :fetch}} =
               Vehicle.handle_event(trigger, :fetch, {:asleep, 30}, limited)

      assert wait > 0
    end
  end

  test "per-car overrides can lengthen the confirmation window without changing any other car" do
    base = data(online_since: System.monotonic_time(:millisecond) - 180_010)

    with_delay = fn seconds ->
      put_in(base.car.settings.wake_confirm_seconds, seconds)
    end

    assert {:keep_state, checked, actions} = response(with_delay.(300), {:ok, @light})
    refute checked.pre_online_check == :confirmed_real
    assert {:state_timeout, 30, :fetch} in actions
    assert {:keep_state, %{pre_online_check: :confirmed_real}, _} = response(base, {:ok, @light})

    assert {:keep_state, %{pre_online_check: :confirmed_real}, _} =
             response(%{with_delay.(0) | online_since: nil}, {:ok, @light})

    assert {:keep_state, %{pre_online_check: :confirmed_fake}, _} =
             response(%{with_delay.(0) | pre_online_check: :confirmed_fake}, {:ok, @light})
  end

  test "a short user collection interval does not speed up idle polling" do
    vehicle = online_event(System.os_time(:millisecond))

    assert {:keep_state_and_data, actions} =
             Vehicle.handle_event(:internal, {:update, {:online, vehicle}}, :online, data())

    assert {:state_timeout, round(Vehicle.default_interval()), :fetch} in actions
  end

  test "suspension only accepts a bounded activity signal for Fleet collectors" do
    state = {:suspended, :online}
    data = data()
    assert :keep_state_and_data = Vehicle.handle_event(:info, :fleet_activity, state, data)
    fleet = %{data | car: %{data.car | fleet_api: true}}

    assert {:keep_state, %{status_only?: true} = pending, {:next_event, :internal, :fetch}} =
             Vehicle.handle_event(:info, :fleet_activity, state, fleet)

    assert :keep_state_and_data = Vehicle.handle_event(:info, :fleet_activity, state, pending)
    assert :keep_state_and_data = Vehicle.handle_event(:info, :fleet_activity, :online, fleet)
  end
end
