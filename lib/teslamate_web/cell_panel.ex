defmodule TeslaMateWeb.CellPanel do
  use Phoenix.Component
  import TeslaMateWeb.PlatformComponents, only: [date_time: 1]

  def panel(assigns) do
    ~H"""
    <section class="data-card cell-observatory" id="cell-map">
      <header>
        <div>
          <p class="section-kicker">电池包 · 极值监测</p><h2>电芯组与温度模组</h2>
        </div>
        <a href="/tesla-account#telemetry" class="text-link">同步采样设置
        <i class="mdi mdi-chevron-right"></i></a>
      </header>
      <div class="cell-legend" aria-label="色标">
        <span :for={status <- [:green, :yellow, :red, :stale]} data-tone={status}><i></i><%= label(
          status
        ) %></span>
      </div>
      <div class="cell-columns">
        <article :for={{type, title, unit, delta, keys} <- sections()}>
          <% block = @cells[type] %>
          <div class="cell-summary">
            <div>
              <h3><%= title %></h3><small>已记录 <%= length(block.items) %> 个编号</small>
            </div>
            <div>
              <small>最近同步差值</small>
              <b><%= if block.latest, do: fmt(block.latest.spread, 1) <> " " <> delta, else: "—" %></b>
            </div>
          </div>
          <div class="cell-extremes">
            <div :for={{name, key, num} <- keys}>
              <span><%= name %></span>
              <b><%= value(@readings[key], unit, type) %></b>
              <small><%= reference(@readings[key], @readings[num]) %></small>
              <time><%= date_time(stamp(@readings[key])) %></time>
            </div>
          </div>
          <div :if={length(block.points) >= 2} class="cell-trend">
            <svg
              viewBox="0 0 280 50"
              preserveAspectRatio="none"
              role="img"
              aria-label={"最近 #{length(block.points)} 组同时间极值差（#{delta}）"}
            >
              <path
                d="M0 46 H280 M0 26 H280 M0 6 H280"
                stroke="currentColor"
                stroke-dasharray="3 4"
                opacity=".2"
              />
              <polyline
                points={line(block.points)}
                stroke="currentColor"
                stroke-width="2.2"
                stroke-linejoin="round"
                fill="none"
                vector-effect="non-scaling-stroke"
              />
            </svg>
            <div>
              <small><%= date_time(hd(block.points).at) %></small><small><%= date_time(
                block.latest.at
              ) %></small>
            </div>
          </div>
          <div :if={length(block.points) < 2} class="cell-pending">等待两组同时上报的极值后绘制趋势</div>
          <div :if={block.items != []} class="cell-matrix">
            <details
              :for={item <- block.items}
              data-tone={item.status}
              id={"sample-#{type}-#{item.id}"}
            >
              <summary>
                <small><i></i>#<%= item.id %></small>
                <b><%= fmt(item.value, precision(type)) %> <%= unit %></b>
                <small><%= label(item.status) %></small>
              </summary>
              <div>
                <span><%= item.edge %> · <%= date_time(item.at) %></span>
                <span><%= if is_nil(item.spread),
                  do: "同帧差值未知",
                  else: "当时极差 #{fmt(item.spread, 1)} #{delta}" %></span>
              </div>
            </details>
          </div>
          <p :if={block.items == []} class="cell-note">尚无同一时间上报的编号与读数。保留独立测量，等待下一组有效上报。</p>
        </article>
      </div>
      <details class="cell-key">
        <summary>读数范围与颜色说明</summary>
        <p>车辆上报最高、最低电压和温度，以及相应编号。每个方块只代表该编号最近一次成为极值的测量。电芯组与温度模组的编号相互独立。缺少或过期的信号无法判断当前状态。</p>
        <p>
          色标按当时整包差值提示，不能据此判断某颗电芯故障。电压差达到 30 / 80 mV、温差达到 5 / 10 °C，或最高温达到 45 / 55 °C 分别显示黄 / 红。超过两分钟或缺少对照值显示灰色。这些是本站观察阈值，受负载、环境与充电状态影响，车辆告警请以车机为准。
        </p>
      </details>
    </section>
    """
  end

  defp sections,
    do: [
      {:voltage, "电芯组电压", "V", "mV",
       [
         {"最低电压", :brick_voltage_min, :num_brick_voltage_min},
         {"最高电压", :brick_voltage_max, :num_brick_voltage_max}
       ]},
      {:temperature, "模组温度", "°C", "°C",
       [
         {"最低温度", :module_temp_min, :num_module_temp_min},
         {"最高温度", :module_temp_max, :num_module_temp_max}
       ]}
    ]

  defp precision(:temperature), do: 1
  defp precision(_), do: 3
  defp stamp(%{measured_at: time}), do: time
  defp stamp(_), do: nil

  defp reference(%{measured_at: t, value: value}, %{measured_at: t, value: n})
       when is_number(n) and is_number(value) and not is_nil(t), do: "编号 ##{trunc(n)}"

  defp reference(_, %{value: n}) when is_number(n), do: "编号 ##{trunc(n)} · 时间不同，未匹配"
  defp reference(_, _), do: "暂无同步编号"
  defp label(:green), do: "平稳"
  defp label(:yellow), do: "关注"
  defp label(:red), do: "偏高"
  defp label(:stale), do: "历史或待测"
  defp label(:partial), do: "待对照"

  defp value(%{value: v}, unit, type) when is_number(v),
    do: fmt(v, precision(type)) <> " " <> unit

  defp value(_, _, _), do: "—"
  defp fmt(v, n), do: :erlang.float_to_binary(v * 1.0, decimals: n)

  defp line(points) do
    top = max(1, Enum.max(Enum.map(points, & &1.spread)))
    times = Enum.map(points, &DateTime.to_unix(&1.at, :microsecond))
    start = hd(times)
    width = max(1, List.last(times) - start)

    Enum.zip_with(points, times, fn p, t ->
      "#{Float.round(280 * (t - start) / width, 2)},#{Float.round(46 - 40 * p.spread / top, 2)}"
    end)
    |> Enum.join(" ")
  end
end
