defmodule TeslaMate.TeslaFleet.Motion do
  @moduledoc "Timestamped velocity samples, independent of complete GPS position snapshots."
  import Ecto.Query
  alias TeslaMate.Repo

  def topic(id), do: "fleet:motion:#{id}"

  def notify(id, field)
      when field in ["VehicleSpeed", "Gear", "BMSState", "disconnected", "cloud"] do
    if Process.whereis(TeslaMate.PubSub) do
      Phoenix.PubSub.broadcast(TeslaMate.PubSub, topic(id), {:motion_changed, id})
    end
  end

  def notify(_, _), do: :ok

  def record(id, "VehicleSpeed", speed, date)
      when is_number(speed) and speed >= 0 and speed <= 250 do
    Repo.insert_all(
      "fleet_speed_samples",
      [%{car_id: id, measured_at: date, kmh: Float.round(speed * 1.609344, 2)}],
      prefix: "private",
      on_conflict: :nothing
    )
  end

  def record(_, _, _, _), do: :ok

  # A single bounded backwards index scan, even after years of readings.
  def history(id, now) do
    samples =
      Repo.all(
        from s in "fleet_speed_samples",
          prefix: "private",
          where: s.car_id == ^id and s.measured_at <= ^now,
          order_by: [desc: s.measured_at],
          limit: 1201,
          select: %{period: type(s.measured_at, :utc_datetime_usec), value: s.kmh}
      )

    case samples do
      [] ->
        []

      [%{period: end_at} | _] ->
        samples
        |> Enum.take_while(&(DateTime.diff(end_at, &1.period) <= 1200))
        |> Enum.reverse()
    end
  end

  def status(id) do
    cloud =
      Repo.one(
        from s in "fleet_status_samples",
          prefix: "private",
          where: s.car_id == ^id,
          order_by: [desc: s.observed_at],
          limit: 1,
          select: %{at: type(s.observed_at, :utc_datetime_usec), state: s.state}
      )

    cutoff = DateTime.add(DateTime.utc_now(), -45)

    disconnected =
      Repo.one(
        from e in "fleet_events",
          prefix: "private",
          where:
            e.car_id == ^id and e.kind == "disconnected" and e.source == "telemetry" and
              e.occurred_at > ^cutoff,
          order_by: [desc: e.occurred_at],
          limit: 1,
          select: type(e.occurred_at, :utc_datetime_usec)
      )

    %{cloud: cloud, disconnected: disconnected}
  end
end
