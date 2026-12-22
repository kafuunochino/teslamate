defmodule TeslaMateWeb.MotionUpdates do
  @moduledoc "Coalesce per-car invalidations and retire stale speed without polling the vehicle."

  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1]
  alias TeslaMate.{PubSub, Vehicles}
  alias TeslaMate.TeslaFleet.Motion
  alias TeslaMate.Vehicles.Vehicle.Summary

  def attach(socket, refresh) do
    socket
    |> assign(subscription: nil, pending_motion: nil, expire_motion: nil)
    |> attach_hook(:motion, :handle_info, fn
      {:motion_changed, id}, socket ->
        {:halt, enqueue(socket, id)}

      %Summary{car: %{id: id}}, socket ->
        {:halt, enqueue(socket, id)}

      {:motion_tick, ref}, %{assigns: %{pending_motion: {ref, _}}} = socket ->
        {:halt, socket |> assign(pending_motion: nil) |> refresh.()}

      {:motion_expiry, ref}, %{assigns: %{expire_motion: {ref, _}}} = socket ->
        {:halt, socket |> assign(expire_motion: nil) |> refresh.()}

      {:motion_tick, _}, socket ->
        {:halt, socket}

      {:motion_expiry, _}, socket ->
        {:halt, socket}

      _, socket ->
        {:cont, socket}
    end)
  end

  def sync(socket) do
    %{subscription: old, report: report, visible?: visible} = socket.assigns
    active = visible and connected?(socket) and Map.get(socket.assigns, :refresh_interval, 5) > 0
    id = if active && report && report.car, do: report.car.id

    socket =
      if old != id do
        if old do
          Vehicles.unsubscribe_from_summary(old)
          Phoenix.PubSub.unsubscribe(PubSub, Motion.topic(old))
        end

        if id do
          Vehicles.subscribe_to_summary(id)
          Phoenix.PubSub.subscribe(PubSub, Motion.topic(id))
        end

        cancel(socket.assigns.pending_motion)
        assign(socket, subscription: id, pending_motion: nil)
      else
        socket
      end

    cancel(socket.assigns.expire_motion)
    # A quiet stream must still lose its "live" label even at 60 s refresh.
    expiry =
      if id do
        now = DateTime.utc_now()

        if speed = TeslaMateWeb.PlatformComponents.speed_sample(report, now) do
          delay = max(1, DateTime.diff(DateTime.add(speed.at, 15), now, :millisecond) + 1)
          timer(:motion_expiry, delay)
        end
      end

    assign(socket, expire_motion: expiry)
  end

  defp enqueue(%{assigns: %{subscription: id, pending_motion: nil}} = socket, id)
       when is_integer(id), do: assign(socket, pending_motion: timer(:motion_tick, 120))

  defp enqueue(socket, _), do: socket

  defp timer(kind, ms) do
    ref = make_ref()
    {ref, Process.send_after(self(), {kind, ref}, ms)}
  end

  defp cancel(nil), do: :ok
  defp cancel({_, timer}), do: Process.cancel_timer(timer)
end
