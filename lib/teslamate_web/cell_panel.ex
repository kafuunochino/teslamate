defmodule TeslaMateWeb.CellPanel do
  use Phoenix.Component
  alias TeslaMateWeb.LineChart
  import TeslaMateWeb.PlatformComponents, only: [date_time: 1, sample_time: 1]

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
              <b><%= if block.latest, do: delta_text(block.latest.spread, delta), else: "—" %></b>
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
          <.trend
            :if={block.points != []}
            id={"cell-trend-#{type}-#{@car_id}"}
            samples={block.points}
            type={type}
            unit={unit}
            delta={delta}
          />
          <div :if={block.points == []} class="cell-pending">等待同一时刻上报最高值与最低值</div>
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
        <p>
          趋势线表示同一时刻的最高值减最低值，图边标注最近最多 60 组同步采样中的最大与最小差值。间隔超过 10 分钟的点用虚线连接，悬停时只显示距离最近的真实采样。时间均为北京时间。
        </p>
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

  defp trend(assigns) do
    rows =
      for sample <- assigns.samples,
          do: %{period: sample.at, value: sample.spread, sample: sample}

    # Ten seconds between readings can be a fraction of a pixel if the car
    # sleeps for hours in between bursts. Preserve real times for gaps and tips.
    first = hd(assigns.samples).at
    last = List.last(assigns.samples).at
    pairs = Enum.chunk_every(assigns.samples, 2, 1, :discard)
    span = DateTime.diff(last, first, :microsecond)
    threshold = span / max(2 * length(pairs), 1)

    crowded? =
      Enum.any?(pairs, fn [a, b] -> DateTime.diff(b.at, a.at, :microsecond) < threshold end)

    gap_seconds = 600
    chart = LineChart.geometry(rows, gap_seconds, false, if(crowded?, do: :samples, else: :time))

    gaps =
      for [a, b] <- Enum.chunk_every(chart.points, 2, 1, :discard),
          b.time - a.time > gap_seconds do
        "M#{a.x} #{a.y}L#{b.x} #{b.y}"
      end

    {low, high} = Enum.min_max_by(chart.points, & &1.value)
    title = if assigns.type == :voltage, do: "压差", else: "温差"

    points =
      for point <- chart.points do
        s = point.sample
        a = endpoint(s.low, s.low_id, assigns.unit, assigns.type)
        b = endpoint(s.high, s.high_id, assigns.unit, assigns.type)

        point
        |> Map.take([:x, :y, :time])
        |> Map.merge(%{
          label: sample_time(s.at),
          formatted: "#{title} #{delta_text(s.spread, assigns.delta)}",
          details: "最低 #{a}\n最高 #{b}"
        })
      end

    ticks = if low.value == high.value, do: [{"最高 / 最低", low}], else: [{"最高", high}, {"最低", low}]
    grid = Enum.map_join(ticks, " ", fn {_, p} -> "M0 #{p.y}H720" end)
    same_day = DateTime.to_date(local(first)) == DateTime.to_date(local(last))

    format =
      cond do
        !same_day -> "%m-%d %H:%M"
        DateTime.diff(last, first, :second) == 0 -> nil
        true -> "%H:%M:%S"
      end

    assigns =
      assign(assigns,
        chart: chart,
        points: points,
        title: title,
        crowded?: crowded?,
        grid: grid,
        gaps: if(gaps != [], do: Enum.join(gaps, " ")),
        ticks: ticks,
        dates:
          for(
            t <- Enum.uniq([first, last]),
            do:
              if(format,
                do: Calendar.strftime(local(t), format),
                else: TeslaMateWeb.PlatformComponents.sample_time(t, "%H:%M:%S")
              )
          )
      )

    ~H"""
    <section class="cell-trend" id={@id} phx-hook="LineChart" data-points={Jason.encode!(@points)}>
      <header>
        <h4 id={@id <> "-title"}><%= @title %>趋势</h4>
        <small><%= length(@points) %> 组同步采样<span :if={@crowded?}> · 按采样顺序</span></small>
      </header>
      <div class="cell-trend__body">
        <div class="cell-trend__scale">
          <span :for={{label, point} <- @ticks} style={"top: #{point.y / 2}%"}>
            <%= label %><b><%= delta_text(point.value, @delta) %></b>
          </span>
        </div>
        <LineChart.plot id={@id} chart={@chart} points={@points} grid={@grid} gaps={@gaps} details />
        <div class="cell-trend__dates" aria-hidden="true">
          <span :for={date <- @dates}><%= date %></span>
        </div>
      </div>
      <div class="cell-trend__actions">
        <p id={@id <> "-help"}>
          悬停、轻触或横滑查看采样值<span :if={length(@points) > 1}>，方向键逐点切换</span>。<span :if={@gaps}>虚线表示间隔超过 10 分钟。</span>
        </p>
        <div :if={length(@points) > 1} class="cell-trend__steps" data-chart-steps>
          <button type="button" data-chart-prev aria-label={"上一组" <> @title}>
            <i class="mdi mdi-chevron-left" aria-hidden="true"></i>
          </button>
          <span data-chart-index><%= length(@points) %> / <%= length(@points) %></span>
          <button type="button" data-chart-next aria-label={"下一组" <> @title} aria-disabled="true">
            <i class="mdi mdi-chevron-right" aria-hidden="true"></i>
          </button>
        </div>
      </div>
    </section>
    """
  end

  defp local(at), do: DateTime.shift_zone!(at, "Asia/Shanghai")

  defp delta_text(spread, unit) do
    n = if Float.round(spread * 1.0, 1) == spread, do: 1, else: 2
    fmt(spread, n) <> " " <> unit
  end

  defp endpoint(value, id, unit, type) do
    digits = precision(type)
    n = if abs(Float.round(value * 1.0, digits) - value) < 1.0e-8, do: digits, else: digits + 1
    fmt(value, n) <> " " <> unit <> if(is_integer(id), do: " · ##{id}", else: "")
  end
end
