defmodule TeslaMateWeb.DashboardLive.Analysis do
  use TeslaMateWeb, :live_view

  alias TeslaMate.Fleet
  alias TeslaMateWeb.VisibleRefresh

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "分析", report: nil, breakdown: "length")
     |> VisibleRefresh.attach(&refresh/1)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply, load(socket, params["car"], params["days"] || 90)}
  end

  @impl true
  def handle_event("select_vehicle", %{"vehicle" => %{"id" => id}}, socket) do
    {:noreply, push_patch(socket, to: ~p"/analysis?car=#{id}&days=#{socket.assigns.report.days}")}
  end

  def handle_event("select_range", %{"days" => days}, socket) do
    car = socket.assigns.report.car
    {:noreply, push_patch(socket, to: ~p"/analysis?car=#{car && car.id}&days=#{days}")}
  end

  def handle_event("breakdown", %{"by" => by}, socket) when by in ~w(length temperature) do
    {:noreply, assign(socket, breakdown: by)}
  end

  defp refresh(%{assigns: %{report: report}} = socket),
    do: load(socket, report.car && report.car.id, report.days)

  defp load(socket, car, days),
    do: assign(socket, report: Fleet.analysis(socket.assigns.current_user, car, days))

  defp change(_, _, 0), do: "上期无记录"
  defp change(nil, _, _), do: "本期数据不足"
  defp change(_, nil, _), do: "上期数据不足"

  defp change(value, previous, _) do
    case divide(value, previous) do
      nil -> "上期基数为零"
      ratio when abs(ratio - 1) < 0.0005 -> "与上期持平"
      ratio -> "较上期 #{if ratio > 1, do: "增加", else: "减少"} #{percentage(abs(1 - ratio) * 100)}"
    end
  end

  defp weekday(n), do: Enum.at(~w(周一 周二 周三 周四 周五 周六 周日), n - 1)
  defp hour(n), do: n |> to_string() |> String.pad_leading(2, "0")

  defp time_label(bin) do
    "#{weekday(bin.weekday)} #{hour(bin.hour)}–#{hour(bin.hour + 2)} 时 · #{bin.count} 次 · #{distance(bin.distance)} · #{duration(bin.duration)}"
  end
end
