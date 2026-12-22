defmodule TeslaMateWeb.LayoutView do
  use TeslaMateWeb, :view

  import Phoenix.Component
  use PhoenixHTMLHelpers

  def theme_controls(assigns) do
    ~H"""
    <div class="theme-controls" role="group" aria-label="页面颜色模式">
      <button
        type="button"
        class="theme-toggle"
        data-theme-toggle
        aria-label="深色模式"
        aria-pressed="false"
        title="切换颜色模式"
      >
        <i class="mdi mdi-white-balance-sunny" data-theme-icon aria-hidden="true"></i>
        <span data-theme-label>颜色模式</span>
      </button>
      <button
        type="button"
        class="theme-system"
        data-theme-system
        aria-label="恢复跟随系统"
        title="恢复跟随系统"
        hidden
      >
        <i class="mdi mdi-theme-light-dark" aria-hidden="true"></i>
        <span>跟随系统</span>
      </button>
    </div>
    """
  end

  # Single source for desktop, mobile and keyboard search. Non-LiveView
  # pages use regular links so their HTTP session checks run on every visit.
  def sections(user) do
    admin =
      if TeslaMate.Accounts.admin?(user) do
        [
          {"/admin/settings", "tune-variant", "系统设置"},
          {"/admin/users", "account-lock-outline", "用户与权限"},
          {"/admin/import", "database-import-outline", "数据导入"}
        ]
      else
        []
      end

    [
      {"car", "爱车", "car-outline",
       [
         {"/dashboard", "view-dashboard-outline", "首页"},
         {"/controls", "car-key", "车辆控制"},
         {"/driving", "gauge", "行车仪表盘"},
         {"/signals", "pulse", "车辆信号"}
       ]},
      {"travel", "出行", "map-marker-path",
       [
         {"/journey", "timeline-clock-outline", "用车动态"},
         {"/trips", "map-marker-path", "行程轨迹"},
         {"/calendar", "calendar-month-outline", "用车日历"},
         {"/geo-fences", "map-marker-radius", "地理围栏"}
       ]},
      {"energy", "能源", "lightning-bolt-outline",
       [
         {"/battery", "car-battery", "电池"},
         {"/charging", "ev-station", "充电"},
         {"/analysis", "chart-box-outline", "用车分析"}
       ]},
      {"service", "车务", "shield-car",
       [
         {"/garage", "car-info", "车辆档案"},
         {"/tires", "car-tire-alert", "四轮胎压"},
         {"/sleep", "weather-night", "休眠记录"},
         {"/vehicles", "car-multiple", "车辆中心"},
         {"/tesla-account", "cloud-key-outline", "Tesla 连接"}
       ]},
      {"profile", "我的", "account-outline",
       [{"/account", "account-circle-outline", "账号设置"} | admin]}
    ]
  end

  def section_active?(conn, items),
    do: Enum.any?(items, fn {path, _, _} -> nav_class(conn, path) end)

  # Cross-session navigation must go through the destination's HTTP plugs.
  # Asking LiveView to navigate first would cause an extra rejected socket join.
  def nav_target(conn, path) do
    with {_, _, %{name: current}} <- conn.private[:phoenix_live_view],
         %{phoenix_live_view: {_, _, _, %{name: ^current}}} <-
           Phoenix.Router.route_info(TeslaMateWeb.Router, "GET", path, conn.host) do
      %{navigate: path}
    else
      _ -> %{href: path}
    end
  end

  def navigation_item(assigns) do
    ~H"""
    <.link
      {nav_target(@conn, @path)}
      data-category={assigns[:category]}
      class={@active && "is-active"}
      aria-current={@active && "page"}
    >
      <i class={"mdi mdi-#{@icon}"} aria-hidden="true"></i><span><%= @label %></span>
    </.link>
    """
  end

  def nav_class(conn, "/") do
    if conn.request_path == "/", do: "is-active", else: nil
  end

  def nav_class(conn, prefix) do
    if String.starts_with?(conn.request_path, prefix), do: "is-active", else: nil
  end
end
