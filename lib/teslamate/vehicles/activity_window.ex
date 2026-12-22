defmodule TeslaMate.Vehicles.ActivityWindow do
  @moduledoc """
  A push-only start condition for optional trip recording. The deadline is
  based on measured activity, never HTTP receipt time, UI events or 'online'.
  Resting responses may shorten a window, but cannot extend one.
  """
  alias TeslaApi.Vehicle
  @window 60
  defstruct [:since, :seen, :deadline, :activity, :blocked_until]

  def configured?, do: Application.get_env(:teslamate, :activity_only, false)
  def smart?, do: configured?() and Application.get_env(:teslamate, :smart_capture, false)

  def new(now \\ DateTime.utc_now()), do: %__MODULE__{since: now, seen: now}

  def interval(%{polling_interval: seconds}) when seconds in 1..45, do: seconds
  def interval(%{polling_interval: seconds}) when is_integer(seconds) and seconds > 45, do: 45
  def interval(_), do: 15

  # Frequency of full snapshots. The one-second speed stream is push-only.
  def interval(settings, activity) do
    base = interval(settings)

    case activity do
      :drive when settings.polling_interval == 0 -> 5
      :drive -> max(5, base)
      :charge -> max(15, base)
      :tail -> max(15, base)
      _ -> base
    end
  end

  # The driver's seat is evidence of use. Connectivity, an unlocked door,
  # auxiliary power and a cloud status of "online" alone are not.
  def event("DriverSeatOccupied", true), do: if(not smart?(), do: :occupied)
  def event("DriverSeatOccupied", false), do: :vacated
  def event("BMSState", "BMSStateDrive"), do: :drive
  def event("BMSState", "BMSStateCharge"), do: :charge
  def event("BMSState", "BMSStateStandby"), do: :rest
  def event("BMSState", _), do: :stopped
  def event("Gear", gear) when gear in ~w(ShiftStateD ShiftStateR ShiftStateN D R N), do: :drive
  def event("Gear", gear) when gear in ~w(ShiftStateP P), do: :park

  def event("VehicleSpeed", speed) when is_number(speed) and speed > 0 and speed <= 250,
    do: :drive

  def event("DetailedChargeState", "DetailedChargeStateCharging"), do: :charge

  def event("DetailedChargeState", state)
      when state in ~w(DetailedChargeStateStopped DetailedChargeStateComplete DetailedChargeStateDisconnected),
      do: :unplug

  def event(field, power)
      when field in ["ACChargingPower", "DCChargingPower"] and is_number(power) and power > 0,
      do: :charge

  def event(_, _), do: nil

  def notify(id, event, date) when not is_nil(event) do
    if configured?() and Process.whereis(TeslaMate.PubSub),
      do:
        Phoenix.PubSub.broadcast(
          TeslaMate.PubSub,
          "fleet:window:#{id}",
          {:fleet_signal, event, date}
        )
  end

  def notify(_, _, _), do: :ok

  def open?(window, now \\ DateTime.utc_now())

  def open?(%__MODULE__{deadline: %DateTime{} = deadline}, now),
    do: DateTime.before?(now, deadline)

  def open?(_, _), do: false

  def observe(window, signal, measured, now \\ DateTime.utc_now()) do
    cond do
      DateTime.diff(now, measured) not in -5..30 ->
        window

      # Connectivity frames can have only whole seconds. A stop at the
      # same second wins over a drive frame, regardless of message order.
      signal in [:rest, :disconnected] and
          DateTime.to_unix(measured) >= DateTime.to_unix(window.seen) ->
        barrier = measured |> DateTime.truncate(:second) |> DateTime.add(999_999, :microsecond)
        %{window | seen: barrier, deadline: nil, activity: nil}

      not DateTime.after?(measured, window.seen) ->
        window

      window.blocked_until && DateTime.before?(now, window.blocked_until) ->
        window

      signal == :occupied and window.activity in [:drive, :charge, :tail] ->
        window

      signal in [:drive, :charge, :occupied] ->
        time = if DateTime.after?(measured, now), do: now, else: measured
        %{window | seen: measured, deadline: DateTime.add(time, @window), activity: signal}

      signal in [:park, :unplug, :stopped, :vacated] and open?(window, now) and
        window.activity in [:drive, :charge, :occupied] and
        not (signal == :vacated and window.activity != :occupied) and
        not (signal == :park and window.activity == :charge) and
          not (signal == :unplug and window.activity == :drive) ->
        # One grace period per stop. Repeated parked samples cannot slide it.
        time = if DateTime.after?(measured, now), do: now, else: measured
        %{window | seen: measured, deadline: DateTime.add(time, @window), activity: :tail}

      true ->
        window
    end
  end

  def snapshot(window, vehicle, now \\ DateTime.utc_now())

  def snapshot(window, %Vehicle{state: "online", drive_state: drive, charge_state: charge}, now)
      when not is_nil(drive) and not is_nil(charge) do
    {signal, at} =
      cond do
        drive.shift_state in ~w(D N R) ->
          {:drive, drive.timestamp}

        charge.charging_state == "Charging" ->
          {:charge, charge.timestamp}

        true ->
          {:stopped,
           Enum.max(Enum.filter([drive.timestamp, charge.timestamp], &is_integer/1), fn -> nil end)}
      end

    with true <- open?(window, now),
         true <- is_integer(at),
         {:ok, measured} <- DateTime.from_unix(at, :millisecond),
         true <- DateTime.diff(now, measured) in -5..30 do
      {:ok, observe(window, signal, measured, now)}
    else
      _ -> :stop
    end
  end

  def snapshot(_, _, _), do: :stop

  def halt(window, seconds \\ 0) do
    now = DateTime.utc_now()

    %{
      window
      | deadline: nil,
        activity: nil,
        seen: Enum.max([now, window.seen], DateTime),
        blocked_until: DateTime.add(now, seconds)
    }
  end
end
