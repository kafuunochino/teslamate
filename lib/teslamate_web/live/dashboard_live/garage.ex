defmodule TeslaMateWeb.DashboardLive.Garage do
  use TeslaMateWeb, :live_view
  alias TeslaMate.{Fleet, Garage}
  alias TeslaMateWeb.VisibleRefresh

  @impl true
  def mount(_, _, socket),
    do: {:ok, socket |> assign(page_title: "车辆档案") |> VisibleRefresh.attach(&refresh/1)}

  @impl true
  def handle_params(params, _, socket),
    do: {:noreply, socket |> assign(car_id: params["car"], year: params["year"]) |> refresh()}

  @impl true
  def handle_event("select_vehicle", %{"vehicle" => %{"id" => id}}, socket),
    do: {:noreply, push_patch(socket, to: ~p"/garage?car=#{id}")}

  def handle_event("year", %{"year" => year}, socket),
    do: {:noreply, push_patch(socket, to: ~p"/garage?car=#{socket.assigns.car_id}&year=#{year}")}

  defp refresh(socket) do
    a = socket.assigns
    report = Garage.report(a.current_user, a.car_id, a.year)
    assign(socket, report: report, car_id: report.car && report.car.id, year: report[:year])
  end

  defp version(%{signals: %{version: %{value: v, at: at}}, updates: [u | _]}) do
    if DateTime.before?(at, u.end_date || u.start_date) && u.version, do: u.version, else: v
  end

  defp version(%{signals: %{version: %{value: v}}}), do: v
  defp version(%{updates: [u | _]}), do: u.version || "—"
  defp version(_), do: "—"
  defp number(:distance, n), do: distance(n)
  defp number(:duration_min, n), do: duration(n)
  defp number(:ascent, n), do: "#{n} m"
  defp number(:energy, n), do: energy(n)
  defp link_to(:energy, id), do: ~p"/charging/#{id}"
  defp link_to(_, id), do: ~p"/trips/#{id}"
end
