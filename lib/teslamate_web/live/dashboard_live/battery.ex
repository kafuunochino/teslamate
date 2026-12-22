defmodule TeslaMateWeb.DashboardLive.Battery do
  use TeslaMateWeb, :live_view

  alias TeslaMate.Fleet
  alias TeslaMate.TeslaFleet.SignalTrends
  alias TeslaMateWeb.BatteryRefresh
  import TeslaMateWeb.BatteryComponents

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "电池", report: nil, level_page: 0, focus: "all")
     |> BatteryRefresh.attach(:battery)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    user = socket.assigns.current_user
    page = socket.assigns.live_action

    {report, title} =
      case page do
        :tires -> {Fleet.tires(user, params["car"], params), "四轮胎压"}
        :battery -> {Fleet.battery(user, params["car"], params["days"] || 90, params), "电池"}
      end

    range = get_in(report, [:trends, :range])
    error = range && range.error && range.error <> " 当前显示最近 24 小时。"

    {:noreply,
     socket
     |> assign(
       battery_page: page,
       page_title: title,
       level_page: 0,
       date_error: error,
       date_draft: nil,
       focus: "all"
     )
     |> BatteryRefresh.loaded(report)}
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
    report = socket.assigns.report
    {:noreply, change_view(socket, id, report.days, get_in(report, [:trends, :range, :params]))}
  end

  def handle_event("select_range", %{"days" => days}, socket) do
    report = socket.assigns.report

    {:noreply,
     change_view(
       socket,
       report.car && report.car.id,
       days,
       get_in(report, [:trends, :range, :params])
     )}
  end

  def handle_event("trend_span", %{"span" => span}, socket) do
    {:noreply, select_trend(socket, SignalTrends.range(%{"span" => span}))}
  end

  def handle_event("edit_trend_dates", params, socket) do
    {:noreply, assign(socket, date_draft: date_fields(params), date_error: nil)}
  end

  def handle_event("trend_dates", params, socket) do
    draft = date_fields(params)

    case SignalTrends.range(draft) do
      %{error: nil} = range -> {:noreply, select_trend(socket, range)}
      %{error: message} -> {:noreply, assign(socket, date_error: message, date_draft: draft)}
    end
  end

  def handle_event("focus_series", %{"series" => series}, socket) do
    report = socket.assigns.report

    valid =
      case socket.assigns.live_action do
        :tires -> series in ~w(all fl fr rl rr)
        :battery -> series in ~w(all module_temp_min module_temp_max inside_temp)
      end

    cond do
      !valid ->
        {:noreply, socket}

      report && report.car &&
          TeslaMate.Accounts.can_access_car?(socket.assigns.current_user, report.car.id) ->
        focus = if socket.assigns.focus == series, do: "all", else: series
        {:noreply, assign(socket, :focus, focus)}

      true ->
        {:noreply, BatteryRefresh.reload(socket)}
    end
  end

  defp date_fields(params) do
    for key <- ["from", "to"], into: %{} do
      date =
        case params[key] do
          <<value::binary-size(10)>> -> value
          _ -> ""
        end

      {key, date}
    end
  end

  defp select_trend(socket, range) do
    case socket.assigns.report do
      %{car: %{id: id}, days: days} -> change_view(socket, id, days, range.params)
      _ -> socket
    end
  end

  defp change_view(socket, id, days, params) do
    page = socket.assigns.live_action
    query = if page == :tires, do: [car: id], else: [car: id, days: days]

    query =
      case params do
        %{"from" => a, "to" => b} -> query ++ [from: a, to: b]
        %{"span" => span} when span != "24h" or page == :tires -> query ++ [span: span]
        _ -> query
      end

    push_patch(socket, to: Routes.dashboard_path(socket, page, query))
  end
end
