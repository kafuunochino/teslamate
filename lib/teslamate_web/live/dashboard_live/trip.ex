defmodule TeslaMateWeb.DashboardLive.Trip do
  use TeslaMateWeb, :live_view

  alias TeslaMate.{Accounts, Fleet}
  alias TeslaMateWeb.{HistoryComponents, SampleChart}

  @impl true
  def mount(%{"id" => id} = params, _session, socket) do
    case Fleet.trip(socket.assigns.current_user, id) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, "行程不存在或你没有访问权限")
         |> redirect(to: Routes.dashboard_path(socket, :trips))}

      report ->
        points =
          report.positions |> downsample(700) |> Enum.map(&Map.take(&1, [:latitude, :longitude]))

        {:ok,
         assign(socket,
           page_title: "行程详情",
           report: Map.drop(report, [:positions]),
           map_points: Jason.encode!(points),
           sample_count: length(report.positions),
           series: SampleChart.build(:trip, report.positions),
           metric: nil,
           back_to_trips:
             HistoryComponents.list_path(
               :trips,
               report.drive.car_id,
               params["days"] || 30,
               params["kind"],
               params["page"] || 1
             )
         )}
    end
  end

  @impl true
  def handle_event("metric", %{"key" => key}, socket) do
    if Accounts.can_access_car?(socket.assigns.current_user, socket.assigns.report.drive.car_id) do
      {:noreply, assign(socket, metric: key)}
    else
      {:noreply, redirect(socket, to: ~p"/trips")}
    end
  end

  defp downsample(points, maximum) when length(points) <= maximum, do: points

  defp downsample(points, maximum) do
    step = max(div(length(points) + maximum - 1, maximum), 1)

    sampled =
      points
      |> Enum.with_index()
      |> Enum.filter(fn {_point, index} -> rem(index, step) == 0 end)
      |> Enum.map(&elem(&1, 0))

    Enum.uniq_by(sampled ++ [List.last(points)], &{&1.latitude, &1.longitude, &1.date})
  end
end
