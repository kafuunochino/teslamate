defmodule TeslaMateWeb.DashboardLive.Sleep do
  use TeslaMateWeb, :live_view
  alias TeslaMate.{Accounts, Fleet, SleepProfile, SleepRange, Vehicles.Vehicle}
  alias TeslaMateWeb.VisibleRefresh
  alias TeslaMate.TeslaFleet.Activity

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(page_title: "休眠记录") |> VisibleRefresh.attach(&refresh/1)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    dates = Map.take(params, ["from", "to"])
    request = if dates == %{}, do: params["days"], else: dates

    socket =
      socket
      |> assign(
        car_id: params["car"],
        request: request,
        draft: nil,
        date_error: nil,
        timeline_month: nil,
        selected_period: nil,
        filter: "wake",
        limit: 12,
        event_page: 1,
        event_filter: "all",
        parking_limit: 4
      )
      |> refresh()

    error = socket.assigns.report.range.error
    {:noreply, assign(socket, date_error: error && error <> " 当前显示最近 24 小时。")}
  end

  @impl true
  def handle_event("select_vehicle", %{"vehicle" => %{"id" => id}}, socket) do
    {:noreply, push_patch(socket, to: sleep_path(id, socket.assigns.request))}
  end

  def handle_event("select_range", %{"days" => days}, socket) do
    {:noreply, push_patch(socket, to: sleep_path(socket.assigns.car_id, days))}
  end

  def handle_event("edit_dates", params, socket) do
    {:noreply, assign(socket, draft: date_fields(params), date_error: nil)}
  end

  def handle_event("search_dates", params, socket) do
    dates = date_fields(params)

    case SleepRange.resolve(dates) do
      %{error: nil} ->
        {:noreply, push_patch(socket, to: sleep_path(socket.assigns.car_id, dates))}

      %{error: message} ->
        {:noreply, assign(socket, draft: dates, date_error: message)}
    end
  end

  def handle_event("select_month", %{"month" => month}, socket) do
    case SleepRange.month(month, SleepRange.local_date(DateTime.utc_now())) do
      nil -> {:noreply, socket}
      dates -> {:noreply, push_patch(socket, to: sleep_path(socket.assigns.car_id, dates))}
    end
  end

  def handle_event("timeline_month", %{"month" => month}, socket) do
    %{current_user: user, report: report} = socket.assigns

    cond do
      !report.car or not Enum.any?(report.panel.months, &(&1.key == month)) ->
        {:noreply, socket}

      panel = Fleet.sleep_month(user, report, month) ->
        {:noreply, assign(socket, report: panel, timeline_month: month, selected_period: nil)}

      true ->
        {:noreply, refresh(socket)}
    end
  end

  def handle_event("inspect", %{"start" => start}, socket) do
    {:noreply, assign(socket, selected_period: start)}
  end

  def handle_event("filter", %{"kind" => kind}, socket) when kind in ["wake", "short", "all"] do
    {:noreply, assign(socket, filter: kind, limit: 12)}
  end

  def handle_event("more", _, socket), do: {:noreply, update(socket, :limit, &(&1 + 24))}

  def handle_event("event_filter", %{"source" => filter}, socket) do
    if List.keymember?(Activity.filters(), filter, 0),
      do: {:noreply, socket |> assign(event_filter: filter, event_page: 1) |> reload_events()},
      else: {:noreply, socket}
  end

  def handle_event("event_page", %{"page" => page}, socket) do
    {:noreply,
     socket |> assign(event_page: TeslaMate.Repo.parse_id(page, :integer)) |> reload_events()}
  end

  def handle_event("more_parking", _, socket),
    do: {:noreply, update(socket, :parking_limit, &(&1 + 8))}

  defp change_text(0), do: "持平"
  defp change_text(n) when n < 0, do: "下降 #{abs(n)} 个百分点"
  defp change_text(n), do: "回升 #{n} 个百分点"

  defp date_fields(params) do
    for key <- ["from", "to"], into: %{} do
      value = params[key]
      {key, if(is_binary(value) and byte_size(value) <= 10, do: value, else: "")}
    end
  end

  defp sleep_path(id, %{"from" => first, "to" => last}),
    do: ~p"/sleep?car=#{id}&from=#{first}&to=#{last}"

  defp sleep_path(id, days), do: ~p"/sleep?car=#{id}&days=#{days}"

  defp day_path(id, day) do
    date = Date.to_iso8601(day)
    sleep_path(id, %{"from" => date, "to" => date})
  end

  defp full_month(%{preset: nil, from: %{day: 1} = first, to: last, today: today}) do
    key = SleepRange.month_id(first)
    if SleepRange.month(key, today)["to"] == Date.to_iso8601(last), do: key
  end

  defp full_month(_), do: nil

  defp refresh(socket) do
    %{current_user: user, car_id: requested, request: request, timeline_month: month} =
      socket.assigns

    report = Fleet.sleep(user, requested, request, month)

    socket
    |> assign(
      report: report,
      request: SleepRange.params(report.range),
      car_id: report.car && report.car.id
    )
    |> VisibleRefresh.automatic(not report.range.historical?)
    |> load_events()
  end

  defp reload_events(socket) do
    %{report: report, current_user: user} = socket.assigns

    if report.car && Accounts.can_access_car?(user, report.car),
      do: load_events(socket),
      else: refresh(socket)
  end

  defp load_events(socket) do
    %{report: report, event_filter: filter, event_page: page} = socket.assigns

    evidence =
      if report.car do
        Activity.overview(
          report.car.id,
          report.range.start_date,
          filter,
          page,
          report.range.end_date
        )
      else
        %{rows: [], page: 1, counts: %{}, pages: 1}
      end

    assign(socket,
      events: evidence.rows,
      event_page: evidence.page,
      event_count: evidence.counts,
      event_pages: evidence.pages
    )
  end

  defp filter(periods, "all"), do: periods

  defp filter(periods, "short"),
    do: Enum.filter(periods, &SleepProfile.short_wake?/1)

  defp filter(periods, "wake"), do: Enum.filter(periods, & &1.wake?)

  defp clock(time),
    do:
      time
      |> DateTime.from_unix!()
      |> DateTime.shift_zone!("Asia/Shanghai")
      |> Calendar.strftime("%Y-%m-%d %H:%M:%S")

  defp event_time(%DateTime{microsecond: {us, _}} = time) do
    local = DateTime.shift_zone!(time, "Asia/Shanghai")
    precision = if rem(us, 1_000) == 0, do: 3, else: 6
    Calendar.strftime(local, "%Y-%m-%d %H:%M:%S.") <> binary_part(fraction(us), 0, precision)
  end

  defp fraction(us), do: us |> Integer.to_string() |> String.pad_leading(6, "0")

  defp sample_span(first, last) do
    us = DateTime.diff(last, first, :microsecond)
    minutes = div(us, 60_000_000)
    seconds = rem(div(us, 1_000_000), 60)
    decimals = rem(us, 1_000_000) |> fraction() |> String.trim_trailing("0")
    prefix = if minutes > 0, do: duration(minutes) <> " ", else: ""
    suffix = if decimals == "", do: "", else: "." <> decimals
    "#{prefix}#{seconds}#{suffix} 秒"
  end

  defp elapsed(seconds) when seconds < 60, do: "#{seconds} 秒"
  defp elapsed(seconds), do: duration(div(seconds, 60))
  defp period_state(:unknown), do: "未记录"
  defp period_state(state), do: state_label(state)

  defp period_label(p),
    do:
      "#{period_state(p.state)} · #{clock(p.start)} 至 #{clock(p.finish)} · #{elapsed(p.seconds)}#{if p.cloud?, do: " · 含云端采样，时间为估算"}"

  defp observation_label(part) do
    source =
      case part.kind do
        :drive -> "含驱动信号"
        :charge -> "含充电信号"
        :telemetry -> "车辆上报"
      end

    span =
      if part.start == part.finish,
        do: clock(part.start),
        else: "#{clock(part.start)} 至 #{clock(part.finish)}"

    "#{source} · #{span} · #{part.count} 个采样时刻"
  end

  defp probe_label(:checking), do: "轻量确认中"
  defp probe_label(:asleep), do: "回到休眠 · 未读详情"
  defp probe_label(:offline), do: "转为离线 · 未读详情"
  defp probe_label(:stream), do: "流式信号确认活动"
  defp probe_label(:telemetry), do: "Fleet 遥测确认活动"
  defp probe_label(:window), do: "持续在线 · 尝试读取详情"
  defp probe_label(:immediate), do: "零等待 · 尝试读取详情"
  defp probe_label(:rate_limited), do: "接口限流 · 等待重试"
  defp probe_label(_), do: "确认中断"

  defp signals(nil), do: []

  defp signals(live) do
    for {key, description} <- [
          sentry_mode: "哨兵模式开启",
          is_preconditioning: "正在预热或预冷",
          is_climate_on: "空调开启",
          is_user_present: "检测到乘员",
          doors_open: "车门开启",
          trunk_open: "后备箱开启",
          frunk_open: "前备箱开启",
          plugged_in: "充电枪已连接"
        ],
        Map.get(live, key) == true,
        do: description
  end
end
