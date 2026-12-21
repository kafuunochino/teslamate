defmodule TeslaMateWeb.DashboardLive.Trips do
  use TeslaMateWeb, :live_view

  alias TeslaMate.Fleet
  alias TeslaMateWeb.{HistoryComponents, VisibleRefresh}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "行程轨迹", report: nil)
     |> VisibleRefresh.attach(&refresh/1)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply, load(socket, params["car"], params["days"] || 30, params["page"], params["kind"])}
  end

  @impl true
  def handle_event("select_vehicle", %{"vehicle" => %{"id" => id}}, socket) do
    report = socket.assigns.report

    {:noreply,
     push_patch(socket, to: HistoryComponents.list_path(:trips, id, report.days, report.kind))}
  end

  def handle_event("select_range", %{"days" => days}, socket) do
    report = socket.assigns.report

    {:noreply,
     push_patch(socket,
       to: HistoryComponents.list_path(:trips, report.car && report.car.id, days, report.kind)
     )}
  end

  def handle_event("select_kind", %{"kind" => kind}, socket) do
    report = socket.assigns.report

    {:noreply,
     push_patch(socket,
       to: HistoryComponents.list_path(:trips, report.car && report.car.id, report.days, kind)
     )}
  end

  defp refresh(%{assigns: %{report: report}} = socket) do
    load(socket, report.car && report.car.id, report.days, report.pagination.page, report.kind)
  end

  defp load(socket, car, days, page, kind) do
    assign(socket, report: Fleet.trips(socket.assigns.current_user, car, days, page, kind))
  end
end
