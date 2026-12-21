defmodule TeslaMateWeb.DashboardLive.Home do
  use TeslaMateWeb, :live_view

  require Logger
  alias TeslaMate.{Fleet, Vehicles}
  alias TeslaMate.Vehicles.Vehicle.Summary

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "首页",
       report: nil,
       visible?: true,
       subscription: nil,
       refresh_timer: nil,
       refresh_token: nil,
       refresh_error: false,
       aggregate_at: nil,
       refreshed_at: nil
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply, socket |> assign(requested_car: params["car"]) |> refresh(true) |> schedule()}
  end

  @impl true
  def handle_event("select_vehicle", %{"vehicle" => %{"id" => id}}, socket) do
    {:noreply, push_patch(socket, to: Routes.dashboard_path(socket, :home, car: id))}
  end

  def handle_event("refresh", _params, socket),
    do: {:noreply, socket |> refresh(true) |> schedule()}

  def handle_event("visibility", %{"visible" => visible}, socket) when is_boolean(visible) do
    socket = assign(socket, visible?: visible)
    socket = if visible, do: refresh(socket), else: subscribe(socket, nil)
    {:noreply, schedule(socket)}
  end

  @impl true
  def handle_info({:refresh, token}, %{assigns: %{refresh_token: token}} = socket)
      when not is_nil(token) do
    {:noreply, socket |> refresh() |> schedule()}
  end

  def handle_info(
        %Summary{car: %{id: id}},
        %{assigns: %{subscription: id, visible?: true}} = socket
      ) do
    # The message is only an invalidation hint. Never trust a queued frame
    # after switching cars, changing account permissions or editing a fence.
    if DateTime.diff(DateTime.utc_now(), socket.assigns.refreshed_at, :millisecond) >= 1000 do
      {:noreply, refresh(socket)}
    else
      {:noreply, socket}
    end
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  defp refresh(socket, force \\ false) do
    now = DateTime.utc_now()
    %{current_user: user, aggregate_at: at, report: previous} = socket.assigns
    full? = force or is_nil(at) or DateTime.diff(now, at) >= 60

    report =
      if full?,
        do: Fleet.home(user, socket.assigns.requested_car),
        else: Fleet.refresh_home(user, previous)

    id = report.car && report.car.id

    socket
    |> assign(
      report: report,
      requested_car: id,
      refresh_error: false,
      refreshed_at: now,
      aggregate_at: if(full?, do: now, else: at)
    )
    |> subscribe(id)
  rescue
    error ->
      Logger.warning("Dashboard refresh failed (#{inspect(error.__struct__)})")

      socket
      |> assign(report: %{cars: [], car: nil}, refresh_error: true, aggregate_at: nil)
      |> subscribe(nil)
  end

  defp subscribe(socket, id) do
    id = if connected?(socket) and socket.assigns.visible?, do: id
    previous = socket.assigns.subscription

    if id != previous do
      if previous, do: Vehicles.unsubscribe_from_summary(previous)
      if id, do: Vehicles.subscribe_to_summary(id)
    end

    assign(socket, subscription: id)
  end

  defp schedule(socket) do
    if timer = socket.assigns.refresh_timer, do: Process.cancel_timer(timer)

    if connected?(socket) and socket.assigns.visible? do
      token = make_ref()
      timer = Process.send_after(self(), {:refresh, token}, 5000)
      assign(socket, refresh_timer: timer, refresh_token: token)
    else
      assign(socket, refresh_timer: nil, refresh_token: nil)
    end
  end

  defp history(report) do
    by_day = Map.new(report.daily_distance, &{&1.period, &1.value})

    days =
      for shift <- -13..0 do
        day = Date.add(report.today, shift)
        %{date: day, km: by_day[day]}
      end

    peak = Enum.max([1 | Enum.map(days, &(&1.km || 0))])

    %{
      days: Enum.map(days, &Map.put(&1, :percent, 100 * (&1.km || 0) / peak)),
      total: Enum.sum(Enum.map(days, &(&1.km || 0))),
      active: Enum.count(days, &(&1.km && &1.km > 0))
    }
  end

  defp shortcuts,
    do: [
      {"door_lock", "lock-outline", "锁车"},
      {"flash_lights", "car-light-high", "闪灯寻车"},
      {"auto_conditioning_start", "fan", "开启空调"},
      {"set_sentry_mode", "shield-search", "哨兵模式"},
      {"set_charge_limit", "battery-charging", "充电上限"}
    ]

  defp switches(report) do
    for {key, icon, label, on, off} <- [
          {:locked, "lock-outline", "车锁", "已上锁", "未上锁"},
          {:sentry_mode, "shield-search", "哨兵", "开启", "关闭"},
          {:is_climate_on, "fan", "空调", "开启", "关闭"},
          {:plugged_in, "ev-plug-type2", "充电枪", "已连接", "未连接"},
          {:doors_open, "car-door", "车门", "开启", "关闭"},
          {:windows_open, "window-open-variant", "车窗", "开启", "关闭"},
          {:frunk_open, "car-lifted-pickup", "前备箱", "开启", "关闭"},
          {:trunk_open, "car-back", "后备箱", "开启", "关闭"}
        ],
        value <- [snapshot_value(report, key)],
        is_boolean(value) do
      %{icon: icon, name: label, value: if(value, do: on, else: off)}
    end
  end
end
