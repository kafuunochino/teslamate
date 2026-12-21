defmodule TeslaApi.StreamTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog
  alias TeslaApi.Stream
  alias TeslaApi.Stream.{State, Data}

  defp state do
    pid = self()
    %State{vehicle_id: 123, receiver: fn value -> send(pid, {:sample, value}) end}
  end

  defp update(value, state) do
    frame = Jason.encode!(%{msg_type: "data:update", tag: "123", value: value})
    assert {:ok, %State{} = after_frame} = Stream.handle_frame({:text, frame}, state)
    Process.cancel_timer(after_frame.timer)
    after_frame
  end

  test "zero power, explicitly missing power and a moving car are distinct readings" do
    s = update("1750000000000,0,300,80,10,60,30.11,120.22,0,P,120,110,60", state())
    assert_receive {:sample, %Data{power: 0, shift_state: "P", time: %DateTime{}}}
    s = update("1750000000001,0,300,80,10,60,30.11,120.22,,P,120,110,60", s)
    assert_receive {:sample, %Data{power: nil, shift_state: "P"}}
    s = update("1750000000002,7,300,80,10,60,30.11,120.22,-2,D,120,110,60", s)

    assert_receive {:sample,
                    %Data{power: -2, shift_state: "D", est_lat: 30.11, est_lng: 120.22} = sample}

    refute inspect(sample) =~ "30.11"
    refute inspect(s) =~ "120.22"
    assert s.last_data == sample
  end

  @tag :capture_log
  test "out of order, truncated and corrupt frames cannot reset the wake check or create a drive" do
    s = update("1750000000000,0,300,80,10,60,30.11,120.22,,P,120,110,60", state())
    assert_receive {:sample, %Data{power: nil} = last}

    for value <- [
          "",
          "1750000000001,1,2,3",
          "#{System.system_time(:millisecond) + 60_000},0,300,80,10,60,30.11,120.22,1,P,120,110,60",
          "bad,0,300,80,10,60,30.11,120.2,2,P,120,110,60",
          "1749999999999,0,300,80,10,60,30.11,120.22,2,P,120,110,60",
          "1750000000001,0,300,80,10,60,30.11,120.22,?,P,120,110,60",
          "1750000000001,7,300,80,10,60,,120.22,2,R,120,110,60",
          "1750000000001,7,300,80,10,60,91,120.22,2,D,120,110,60"
        ] do
      assert update(value, s).last_data == last
      refute_received {:sample, _}
    end
  end

  test "invalid JSON and provider error messages never echo the payload" do
    log =
      capture_log(fn ->
        for value <- [
              "private-example",
              Jason.encode!(%{
                msg_type: "data:error",
                tag: "123",
                error_type: "vehicle_error",
                value: "private-example"
              }),
              Jason.encode!(%{
                msg_type: "data:error",
                tag: "123",
                error_type: "client_error",
                value: "private-example"
              })
            ] do
          {reply, s} = Stream.handle_frame({:text, value}, state())
          assert reply in [:ok, :close]
          Process.cancel_timer(s.timer)
        end
      end)

    assert log =~ "Invalid streaming frame"
    refute log =~ "private-example"
  end

  test "a long idle stream still uses a bounded retry timer" do
    s = %{state() | auth: %TeslaApi.Auth{token: "test"}, timeouts: 100_000}
    assert {:reply, _, %{timer: timer}} = Stream.handle_info(:subscribe, s)
    assert Process.cancel_timer(timer) in 1..30_000
  end
end
