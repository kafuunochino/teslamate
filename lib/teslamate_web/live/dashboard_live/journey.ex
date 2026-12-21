defmodule TeslaMateWeb.DashboardLive.Journey do
  use TeslaMateWeb, :live_view
  alias TeslaMate.Fleet
  alias TeslaMateWeb.VisibleRefresh

  @filters [
    {"all", "全部", "timeline-clock-outline"},
    {"drive", "行程", "map-marker-path"},
    {"charge", "充电", "ev-station"},
    {"update", "软件更新", "update"}
  ]
  @impl true
  def mount(_, _, socket) do
    {:ok,
     socket |> assign(page_title: "用车动态", filters: @filters) |> VisibleRefresh.attach(&refresh/1)}
  end

  @impl true
  def handle_params(params, _, socket) do
    filter = if List.keymember?(@filters, params["type"], 0), do: params["type"], else: "all"

    {:noreply,
     socket |> assign(car_id: params["car"], page: params["page"], type: filter) |> refresh()}
  end

  @impl true
  def handle_event("select_vehicle", %{"vehicle" => %{"id" => id}}, socket) do
    {:noreply, push_patch(socket, to: ~p"/journey?car=#{id}&type=#{socket.assigns.type}")}
  end

  defp refresh(socket) do
    a = socket.assigns
    report = Fleet.journey(a.current_user, a.car_id, a.type, a.page)
    days = Enum.chunk_by(report.items, fn {_, item} -> day(item.start_date) end)

    assign(socket,
      report: report,
      days: days,
      page: report.page,
      car_id: report.car && report.car.id
    )
  end

  defp day(date), do: date |> DateTime.shift_zone!("Asia/Shanghai") |> DateTime.to_date()
  defp clock(date), do: Calendar.strftime(DateTime.shift_zone!(date, "Asia/Shanghai"), "%H:%M")

  defp title("drive", item),
    do:
      location_label(item.start_geofence || item.start_address) <>
        " → " <> location_label(item.end_geofence || item.end_address)

  defp title("charge", item), do: location_label(item.geofence || item.address)
  defp title("update", item), do: item.version || "版本号未记录"

  defp description("drive", row),
    do: "#{duration(row.duration_min)} · 最高时速 #{row.speed_max || "—"} km/h"

  defp description("charge", row),
    do:
      "#{duration(row.duration_min)} · #{row.start_battery_level || "—"}% → #{row.end_battery_level || "—"}%"

  defp description("update", row),
    do: if(row.end_date, do: "完成于 " <> date_time(row.end_date), else: "未记录完成时间")

  defp number("drive", row), do: distance(row.distance)
  defp number("charge", row), do: energy(row.charge_energy_added)
  defp number("update", _), do: "车机系统"
  defp link_to("drive", id), do: ~p"/trips/#{id}"
  defp link_to("charge", id), do: ~p"/charging/#{id}"
  defp link_to("update", _), do: nil
end
