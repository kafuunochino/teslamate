defmodule TeslaMateWeb.PortalPreview do
  @moduledoc """
  Read-only previews of the real dashboard templates, backed only by constants.
  Never mount a LiveView, query Fleet/Repo, or subscribe to vehicle updates here.
  """
  use Phoenix.Component
  import TeslaMateWeb.PlatformComponents

  alias TeslaMate.Log.Car
  alias TeslaMate.Locations.GeoFence
  alias TeslaMateWeb.DashboardLive

  attr :page, :string, required: true
  attr :title, :string, required: true
  attr :class, :string, default: ""

  def preview(assigns) do
    ~H"""
    <figure class={["portal-demo portal-ui-demo", @class]}>
      <div class="portal-demo-toolbar">
        <span><i class="mdi mdi-monitor-dashboard" aria-hidden="true"></i> <%= @title %></span>
        <span class="portal-demo-badge">实际界面 · 虚拟数据</span>
      </div>
      <div class="portal-preview-stage">
        <iframe
          src={"/preview/#{@page}"}
          title={"#{@title}，真实组件与虚拟数据的只读示例"}
          class="portal-preview-screen"
          width="1440"
          height="1100"
          sandbox="allow-same-origin"
          tabindex="-1"
          inert
          loading="lazy"
        ></iframe>
        <button
          type="button"
          class="portal-preview-open"
          data-preview-page={@page}
          data-preview-title={@title}
          aria-haspopup="dialog"
          aria-label={"放大查看#{@title}实际界面"}
        >
          <span><i class="mdi mdi-arrow-expand-all" aria-hidden="true"></i> 放大查看实际界面</span>
        </button>
      </div>
      <figcaption>虚拟数据演示 · 非真实地图、地点或车辆记录</figcaption>
    </figure>
    """
  end

  def document(page, stylesheet \\ "/assets/app.css")
      when page in ["home", "trips", "trip", "charging"] do
    assigns = %{
      __changed__: nil,
      page: if(page == "trip", do: "trips", else: page),
      stylesheet: stylesheet,
      content: content(page),
      navigation: [
        {"home", "view-dashboard-outline", "首页"},
        {"driving", "gauge", "行车仪表盘"},
        {"trips", "map-marker-path", "行程轨迹"},
        {"battery", "car-battery", "电池"},
        {"charging", "ev-station", "充电"},
        {"analysis", "chart-box-outline", "分析"},
        {"calendar", "calendar-month-outline", "用车日历"},
        {"sleep", "weather-night", "休眠记录"},
        {"vehicles", "car-key", "车辆中心"},
        {"tesla-account", "cloud-key-outline", "Tesla 连接"},
        {"geo-fences", "map-marker-radius", "地理围栏"}
      ]
    }

    ~H"""
    <!DOCTYPE html>
    <html lang="zh-Hans" data-theme="light">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="robots" content="noindex, nofollow" />
        <title>特友会 · 虚拟数据界面示例</title>
        <link rel="stylesheet" href={@stylesheet} />
      </head>
      <body class="platform-body portal-sample-body" inert>
        <div class="platform-shell">
          <aside id="platform-sidebar" class="platform-sidebar" aria-label="示例主菜单">
            <div class="sidebar-brand">
              <a>
                <span class="brand-mark"></span>
                <div><strong>特友会</strong><small>车辆数据中心</small></div>
              </a>
            </div>
            <nav class="sidebar-nav">
              <p>车辆数据</p>
              <a :for={{key, icon, label} <- @navigation} class={if key == @page, do: "is-active"}>
                <i class={"mdi mdi-#{icon}"}></i><span><%= label %></span>
              </a>
            </nav>
            <div class="sidebar-account">
              <div class="account-avatar">演</div>
              <div><strong>演示用户</strong><small>普通用户</small></div>
              <i class="mdi mdi-account-cog-outline"></i>
            </div>
          </aside>
          <div class="platform-main">
            <header class="mobile-topbar platform-topbar">
              <button id="sidebar-open" type="button" aria-label="示例菜单">
                <i class="mdi mdi-menu"></i>
              </button>
              <a class="app-wordmark"><span class="brand-mark"></span>特友会</a>
              <nav class="primary-tabs" aria-label="主要分类">
                <a
                  :for={
                    {name, icon, pages} <- [
                      {"爱车", "car-outline", ["home"]},
                      {"出行", "map-marker-path", ["trips"]},
                      {"能源", "lightning-bolt-outline", ["charging"]},
                      {"车务", "shield-car", []},
                      {"我的", "account-outline", []}
                    ]
                  }
                  class={@page in pages && "is-active"}
                >
                  <i class={"mdi mdi-#{icon}"}></i><span><%= name %></span>
                </a>
              </nav>
              <div class="topbar-actions">
                <TeslaMateWeb.LayoutView.theme_controls />
                <a class="topbar-account" aria-label="示例账号设置">
                  <i class="mdi mdi-account-circle-outline"></i>
                </a>
              </div>
            </header>
            <main class="platform-content">
              <p class="portal-sample-notice">虚拟数据演示 · 全部为虚构车辆、地点及记录</p>
              <%= @content %>
            </main>
            <footer class="platform-footer footer">北京时间（UTC+8） · 虚拟数据演示</footer>
          </div>
        </div>
      </body>
    </html>
    """
    |> Phoenix.HTML.Safe.to_iodata()
    |> IO.iodata_to_binary()
  end

  defp content("home"), do: DashboardLive.Home.render(%{base_assigns() | report: home()})
  defp content("trips"), do: DashboardLive.Trips.render(%{base_assigns() | report: trips()})

  defp content("trip") do
    report = trip()

    base_assigns()
    |> Map.merge(%{
      report: report,
      back_to_trips: "/preview/trips",
      series: TeslaMateWeb.SampleChart.build(:trip, report.positions),
      sample_count: length(report.positions),
      metric: nil,
      map_points: Jason.encode!(report.positions),
      map_preview: route_map(%{__changed__: nil})
    })
    |> DashboardLive.Trip.render()
  end

  defp content("charging") do
    assigns = %{__changed__: nil, report: charging()}

    ~H"""
    <div class="platform-page history-page">
      <header class="page-heading">
        <div>
          <p class="page-kicker">补能与成本</p>
          <h1>充电</h1>
          <p>充电会话、能量、成本与常用站点统一管理。</p>
        </div>
        <.vehicle_picker cars={@report.cars} current_car={@report.car} />
      </header>
      <TeslaMateWeb.EnergyOverview.summary report={@report} mode={:charging} />
      <TeslaMateWeb.ChargingHistory.history report={@report} />
    </div>
    """
  end

  defp base_assigns do
    %{
      __changed__: nil,
      report: nil,
      current_user: nil,
      refresh_error: false,
      refreshed_at: time(),
      # Only route helpers consume this assign; a bare connection keeps static
      # rendering independent of a running endpoint or LiveView socket.
      socket: %Plug.Conn{}
    }
  end

  defp car, do: %Car{id: 0, name: "Model Y · 示例车辆", vin: "DEMO0000000000000"}
  defp place(name), do: %GeoFence{name: name <> " · 示例"}
  defp time, do: ~U[2026-09-18 09:30:00Z]

  defp home do
    %{
      car: car(),
      cars: [car()],
      live: nil,
      state: %{state: :online},
      today: DateTime.to_date(time()),
      daily_distance:
        bars([40.5, 14, 56, 20.1, 13.8, 17.1, 78.2, 48, 13, 0, 35.2, 18.8, 28.4, 42.6]),
      reconnect: false,
      signals: %{speed: %{at: time(), value: 56.0}},
      pressures: %{fl: 2.9, fr: 2.9, rl: 2.9, rr: 2.9, measured_at: time()},
      update: %{version: "2026.26"},
      position: %{
        date: time(),
        battery_level: 72,
        rated_battery_range_km: 356.8,
        odometer: 12860.5,
        elevation: 386,
        outside_temp: 23.5,
        latitude: 0.0,
        longitude: 0.0
      },
      location: place("山间观景台"),
      drive_stats: %{count: 38, distance: 1286.4, duration_min: 1548},
      charge_stats: %{count: 7, energy_added: 186.4, cost: 158.44, cost_count: 7},
      recent_drives: Enum.take(drives(), 2),
      recent_drive_energy: drive_energy(),
      recent_charges: Enum.take(sessions(), 2)
    }
  end

  defp trips do
    %{
      car: car(),
      cars: [car()],
      days: 30,
      kind: "all",
      pagination: %{page: 1, page_size: 20, total_count: 4, total_pages: 1, from: 1, to: 4},
      stats: %{
        count: 4,
        distance: 125.0,
        duration_min: 151,
        average_distance: 31.25,
        max_speed: 94
      },
      daily_distance: bars([35.2, 18.8, 28.4, 42.6]),
      drives: drives(),
      drive_energy: drive_energy(),
      destinations: [
        %{label: "创意园 · 示例", distance: 28.4, count: 1},
        %{label: "湖畔公园 · 示例", distance: 18.8, count: 1},
        %{label: "山间观景台 · 示例", distance: 42.6, count: 1},
        %{label: "城市展览馆 · 示例", distance: 35.2, count: 1}
      ]
    }
  end

  defp drives do
    Enum.map(
      [
        {1, "湖畔公园", "山间观景台", 42.6, 48, 386, 145},
        {2, "示例住宅", "创意园", 28.4, 36, 52, 67},
        {3, "创意园", "湖畔公园", 18.8, 25, 36, 48},
        {4, "示例住宅", "城市展览馆", 35.2, 42, 86, 94}
      ],
      fn {id, start, destination, km, minutes, ascent, descent} ->
        %{
          id: id,
          start_geofence: place(start),
          end_geofence: place(destination),
          start_address: nil,
          end_address: nil,
          start_date: DateTime.add(time(), -(id - 1) * 86400 - minutes * 60),
          distance: km,
          duration_min: minutes,
          speed_max: 78 + id * 4,
          ascent: ascent,
          descent: descent
        }
      end
    )
  end

  defp trip do
    drive =
      hd(drives())
      |> Map.merge(%{
        car_id: 0,
        end_date: time(),
        outside_temp_avg: 23.5,
        start_km: 12817.9,
        end_km: 12860.5,
        start_rated_range_km: 399.4,
        end_rated_range_km: 356.8,
        power_max: 96,
        power_min: -42
      })

    energy =
      drive_energy()[1]
      |> Map.merge(%{
        start_sample_at: drive.start_date,
        end_sample_at: drive.end_date,
        start_energy: 41.82,
        end_energy: 35.6,
        start_offset_seconds: 0,
        end_offset_seconds: 0
      })

    # Four samples per illustrated segment keep gaps under two minutes.
    positions =
      for index <- 0..44 do
        segment = min(div(index, 4), 10)
        part = (index - segment * 4) / 4
        {x, y} = Enum.at(route_points(), segment)
        {u, v} = Enum.at(route_points(), segment + 1)

        %{
          speed:
            if(index in [0, 44],
              do: 0,
              else: round(53 + 17 * :math.sin(index / 3) + 12 * :math.cos(index))
            ),
          power: round(27 + 38 * :math.sin(index)),
          battery_level: 83 - div(index, 4),
          elevation: round(145 + 241 * index / 44 + 29 * :math.sin(index / 3)),
          longitude: (x + (u - x) * part) / 10000,
          latitude: (y + (v - y) * part) / 10000,
          date: DateTime.add(drive.start_date, div(index * 48 * 60, 44))
        }
      end

    %{drive: drive, energy: energy, positions: positions}
  end

  # These are illustration-space coordinates, not a recorded GPS track.
  defp route_points do
    [
      {120, 440},
      {220, 440},
      {270, 410},
      {270, 310},
      {375, 310},
      {455, 260},
      {530, 260},
      {580, 200},
      {650, 200},
      {705, 145},
      {795, 145},
      {850, 100}
    ]
  end

  defp route_map(assigns) do
    points = Enum.map_join(route_points(), " ", fn {x, y} -> "#{x},#{y}" end)
    assigns = assign(assigns, :points, points)

    ~H"""
    <svg
      class="portal-route-map"
      viewBox="0 0 1000 560"
      role="img"
      aria-label="虚拟行程地图：从湖畔公园经过示例道路，到达山间观景台"
    >
      <rect width="1000" height="560" class="sample-map-ground" />
      <path class="sample-map-park" d="M0 315 190 330 210 510 110 560H0Z" />
      <path class="sample-map-park" d="M685 0 650 80 735 115 855 70 940 140 1000 110V0Z" />
      <path
        class="sample-map-water"
        d="M0 210Q160 150 305 190T560 125 815 265 1000 235V305Q850 325 725 250T565 190 290 250 0 280Z"
      />
      <g class="sample-map-blocks">
        <rect x="75" y="50" width="98" height="70" rx="12" />
        <rect x="210" y="45" width="125" height="86" rx="12" />
        <rect x="378" y="45" width="100" height="90" rx="12" />
        <rect x="322" y="365" width="95" height="128" rx="12" />
        <rect x="473" y="355" width="130" height="110" rx="12" />
        <rect x="651" y="353" width="127" height="140" rx="12" />
        <rect x="834" y="362" width="98" height="128" rx="12" />
      </g>
      <g class="sample-map-road-edge">
        <path d="M0 155H510L670 40M50 0V155M195 0V165M365 0V175M0 515H1000M455 560V330L375 310M625 560V290M805 560V320L915 210V0M0 375H260M575 0V180" />
        <polyline points={@points} />
      </g>
      <g class="sample-map-roads">
        <path d="M0 155H510L670 40M50 0V155M195 0V165M365 0V175M0 515H1000M455 560V330L375 310M625 560V290M805 560V320L915 210V0M0 375H260M575 0V180" />
        <polyline points={@points} />
      </g>
      <g class="sample-map-labels">
        <text x="82" y="360">湖畔公园</text>
        <text x="360" y="535">环湖路 · 示例</text>
        <text x="663" y="398">创意园区</text>
        <text x="777" y="47">山间绿地</text>
      </g>
      <polyline class="sample-map-route-halo" points={@points} />
      <polyline class="sample-map-route" points={@points} />
      <g class="sample-map-directions">
        <path d="m245 417 10-7-10-7M485 253l10 7-10 7M744 138l10 7-10 7" />
      </g>
      <circle cx="120" cy="440" r="17" class="sample-map-start" />
      <circle cx="850" cy="100" r="17" class="sample-map-end" />
      <g class="sample-map-markers">
        <text x="120" y="446">起</text>
        <text x="850" y="106">终</text>
      </g>
      <g class="sample-map-bubble">
        <rect x="40" y="462" width="178" height="33" rx="9" />
        <text x="129" y="484">湖畔公园 · 出发</text>
        <rect x="724" y="174" width="230" height="33" rx="9" />
        <text x="839" y="196">山间观景台 · 到达</text>
      </g>
      <g class="sample-map-legend">
        <rect x="23" y="20" width="254" height="35" rx="10" />
        <text x="150" y="43">虚拟路线演示 · 非真实道路</text>
      </g>
    </svg>
    <div class="portal-route-mobile-labels" aria-label="虚拟路线的起点与终点">
      <span><i class="route-label-start"></i> 起点 · 湖畔公园</span>
      <span><i class="route-label-end"></i> 终点 · 山间观景台</span>
      <small>虚拟路线演示 · 非真实道路</small>
    </div>
    """
  end

  defp drive_energy do
    Map.new(
      [{1, 6.22, 146.0}, {2, 4.18, 147.2}, {3, 2.96, 157.4}, {4, 5.35, 152.0}],
      fn {id, kwh, consumption} ->
        {id, %{source: :fleet_battery, energy_kwh: kwh, consumption_wh_km: consumption}}
      end
    )
  end

  defp charging do
    %{
      car: car(),
      cars: [car()],
      days: 30,
      kind: "all",
      battery_data: %{battery_level: %{value: 72, fresh?: false, measured_at: time()}},
      pagination: %{page: 1, page_size: 20, total_count: 7, total_pages: 1, from: 1, to: 7},
      stats: %{
        count: 7,
        unpriced_count: 0,
        fast_count: 2,
        regular_count: 5,
        unknown_count: 0,
        paired_count: 7,
        paired_cost: 158.44,
        energy_added: 186.4,
        energy_used: 198.2,
        cost: 158.44,
        priced_energy_added: 186.4,
        cost_count: 7,
        official_count: 7,
        input_count: 5,
        input_estimate_count: 2,
        duration_min: 1632,
        loss_kwh: 8.5,
        loss_count: 5
      },
      daily_energy: bars([27.5, 0, 24.8, 0, 26.1, 0, 31.8, 0, 22.4, 0, 25.2, 0, 28.6, 0]),
      sessions: sessions(),
      stations: [
        %{label: "示例家用充电桩", count: 5, energy: 132.6, cost: 78.24, cost_count: 5},
        %{label: "示例公共充电站", count: 2, energy: 53.8, cost: 80.2, cost_count: 2}
      ]
    }
  end

  defp sessions do
    Enum.map(
      [
        {1, 28.6, 30.2, 42.40, 24},
        {2, 25.2, 26.9, 37.80, 20},
        {3, 22.4, 23.8, 13.22, 270},
        {4, 31.8, 33.9, 18.76, 360},
        {5, 26.1, 27.9, 15.40, 298},
        {6, 24.8, 26.2, 14.63, 330},
        {7, 27.5, 29.3, 16.23, 330}
      ],
      fn {id, added, used, cost, duration} ->
        fast = id <= 2
        start = DateTime.add(time(), -(id * 2 - 1) * 86400 + 3600)

        %{
          id: id,
          start_date: start,
          end_date: DateTime.add(start, duration * 60),
          geofence: place(if(fast, do: "公共充电站", else: "家用充电桩")),
          address: nil,
          fast_charger: fast,
          start_battery_level: 32,
          end_battery_level: 80,
          charge_energy_added: added,
          charge_energy_used: used,
          duration_min: duration,
          cost: cost,
          energy: %{
            battery_source: :fleet_battery,
            input_source: if(fast, do: :estimate, else: :fleet_ac),
            loss_kwh: if(!fast, do: used - added),
            loss_percent: if(!fast, do: (used - added) / used * 100)
          }
        }
      end
    )
  end

  defp bars(values) do
    first = Date.add(DateTime.to_date(time()), 1 - length(values))

    values
    |> Enum.with_index()
    |> Enum.map(fn {value, index} ->
      %{period: Date.add(first, index), value: value}
    end)
  end
end
