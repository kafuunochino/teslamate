defmodule TeslaMateWeb.DashboardLive.Battery do
  use TeslaMateWeb, :live_view

  alias TeslaMate.Fleet
  alias TeslaMateWeb.BatteryRefresh
  import TeslaMateWeb.BatteryComponents

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "电池", report: nil, level_page: 0)
     |> BatteryRefresh.attach(:battery)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    report = Fleet.battery(socket.assigns.current_user, params["car"], params["days"] || 90)

    {:noreply, BatteryRefresh.loaded(assign(socket, level_page: 0), report)}
  end

  @impl true
  def handle_event("previous_levels", _, socket) do
    days = socket.assigns.report && socket.assigns.report[:levels]
    last = if days, do: div(length(days) - 1, 28), else: 0
    {:noreply, update(socket, :level_page, &min(&1 + 1, last))}
  end

  def handle_event("next_levels", _, socket),
    do: {:noreply, update(socket, :level_page, &max(&1 - 1, 0))}

  def handle_event("select_vehicle", %{"vehicle" => %{"id" => id}}, socket) do
    {:noreply,
     push_patch(socket,
       to: Routes.dashboard_path(socket, :battery, car: id, days: socket.assigns.report.days)
     )}
  end

  def handle_event("select_range", %{"days" => days}, socket) do
    car_id = socket.assigns.report.car && socket.assigns.report.car.id

    {:noreply,
     push_patch(socket, to: Routes.dashboard_path(socket, :battery, car: car_id, days: days))}
  end
end
