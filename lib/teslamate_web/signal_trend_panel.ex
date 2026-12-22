defmodule TeslaMateWeb.SignalTrendPanel do
  use Phoenix.Component
  alias TeslaMate.TeslaFleet.SignalTrends
  alias TeslaMateWeb.LineChart
  import TeslaMateWeb.PlatformComponents, only: [format_number: 2, sample_time: 1, date_time: 1]

  @tires [:fl, :fr, :rl, :rr]
  @temperature [:module_temp_max, :module_temp_min, :inside_temp]
  @labels %{
    module_temp_max: "模组最高",
    module_temp_min: "模组最低",
    inside_temp: "车内温度",
    pack_voltage: "电池包电压",
    fl: "左前",
    fr: "右前",
    rl: "左后",
    rr: "右后"
  }

  attr :car_id, :integer, required: true
  attr :trends, :map, required: true
  attr :readings, :map, required: true
  attr :focus, :string, required: true
  attr :draft, :map, default: nil
  attr :error, :string, default: nil

  def panel(assigns) do
    range = assigns.trends.range
    tires? = assigns.trends.group == :tires
    options = if tires?, do: @tires, else: @temperature
    fields = Enum.filter(options, &(assigns.focus in ["all", Atom.to_string(&1)]))

    assigns =
      assign(assigns,
        range: range,
        fields: fields,
        tires?: tires?,
        spread: if(tires?, do: tire_spread(assigns.readings)),
        options: options,
        extremes: if(tires?, do: options, else: options ++ [:pack_voltage]),
        series: assigns.trends.series,
        context: "#{assigns.car_id}-#{range.span || range.from}-#{range.span || range.to}"
      )

    ~H"""
    <section
      class={["data-card", "battery-trends", @tires? && "tire-trends"]}
      id={if @tires?, do: "tire-trends", else: "battery-trends"}
      aria-labelledby="trends-title"
    >
      <div class="data-card__header">
        <div>
          <p class="section-kicker">本地采样 · 北京时间</p>
          <h2 id="trends-title"><%= if @tires?, do: "胎压历史", else: "温度与电压趋势" %></h2>
        </div>
        <div class="battery-trends__presets" role="group" aria-label="曲线时间范围">
          <button
            :for={{key, label} <- SignalTrends.presets()}
            type="button"
            phx-click="trend_span"
            phx-value-span={key}
            aria-pressed={to_string(@range.span == key)}
          >
            <%= label %>
          </button>
        </div>
      </div>
      <div class="battery-trends__query">
        <div>
          <strong :if={@range.span}><%= date_time(@range.start_date) %> 至 <%= date_time(
            @range.end_date
          ) %></strong>
          <strong :if={!@range.span}><%= @range.from %><%= if @range.to != @range.from,
            do: " 至 #{@range.to}" %></strong>
          <span>日期只筛选曲线，顶部读数始终显示最近一次采样。</span>
        </div>
        <form id="battery-trend-dates" phx-change="edit_trend_dates" phx-submit="trend_dates">
          <label :for={
            {name, label, date} <- [{"from", "开始日期", @range.from}, {"to", "结束日期", @range.to}]
          }>
            <span class="is-sr-only"><%= label %></span>
            <input
              class="input"
              type="date"
              id={"trend-#{name}"}
              name={name}
              value={if @draft, do: @draft[name], else: Date.to_iso8601(date)}
              min="2000-01-01"
              max={Date.to_iso8601(@range.today)}
              required
            />
          </label>
          <button type="submit" class="button" phx-disable-with="查询中…"><i
            class="mdi mdi-magnify"
            aria-hidden="true"
          ></i>查询</button>
        </form>
      </div>
      <p :if={@error} class="battery-trends__error" role="alert" id="trend-date-error">
        <%= @error %>
      </p>

      <div class="battery-trends__panels">
        <section class="battery-graph">
          <header>
            <h3 :if={!@tires?}><i class="mdi mdi-thermometer" aria-hidden="true"></i>电池与车内温度</h3>
            <h3 :if={@tires?}><i class="mdi mdi-car-tire-alert" aria-hidden="true"></i>四轮对比 · bar</h3>
            <span :if={@spread} class="tire-spread">同次记录四轮压差 <b><%= @spread %></b></span>
            <button
              :if={@focus != "all"}
              type="button"
              phx-click="focus_series"
              phx-value-series="all"
            >对比全部</button>
            <span :if={@focus == "all"}>点击读数单独查看</span>
          </header>
          <div class="battery-graph__metrics">
            <button
              :for={field <- @options}
              type="button"
              phx-click="focus_series"
              class={["battery-signal", "series-#{field}"]}
              phx-value-series={field}
              aria-pressed={to_string(field in @fields)}
            >
              <.reading field={field} reading={@readings[field]} />
            </button>
          </div>
          <.graph
            id={if @tires?, do: "tire-trend", else: "temperature-trend"}
            title={if @tires?, do: "胎压", else: "温度"}
            fields={@fields}
            series={@series}
            context={@context}
          />
        </section>

        <section :if={!@tires?} class="battery-graph">
          <header>
            <h3><i class="mdi mdi-flash-outline" aria-hidden="true"></i>电池包电压</h3>
            <span>整包直流电压</span>
          </header>
          <div class="battery-graph__metrics voltage-metrics">
            <div class="battery-signal series-pack_voltage">
              <.reading field={:pack_voltage} reading={@readings[:pack_voltage]} />
            </div>
            <div class="battery-signal voltage-delta">
              <span>区间变化幅度</span>
              <strong><%= amplitude(@series.pack_voltage) %></strong>
              <small>最高值 − 最低值</small>
            </div>
          </div>
          <.graph
            id="pack-voltage-trend"
            title="整包电压"
            fields={[:pack_voltage]}
            series={@series}
            context={@context}
          />
        </section>
      </div>

      <details class="battery-trends__details" id="battery-trend-extrema">
        <summary>查看区间极值与采样时间</summary>
        <div :for={field <- @extremes} class={"series-#{field}"}>
          <span><i class="trend-dot"></i><%= name(field) %> · <%= @series[field].count %> 笔</span>
          <span :for={{title, point} <- [{"最低", @series[field].low}, {"最高", @series[field].high}]}>
            <%= title %> <b><%= if point, do: amount(field, point.value), else: "—" %></b>
            <small :if={point}><%= sample_time(point.period) %></small>
          </span>
        </div>
        <p :if={@tires?}>按车辆上报或旧行程记录的时间绘图。仅在四轮最近一次记录的时间一致时计算压差。轮胎温度和行驶状态都会影响胎压，请以车门铭牌标注的冷胎压力为准。</p>
        <p :if={!@tires?}>电池温度为车辆分别上报的最高、最低模组温度。车内温度合并了旧行程采样。整包电压只用车辆上报值，早期仅保留最后一笔。</p>
        <p>缺少采样超过 10 分钟时曲线断开。采样较多时保留各段的高低点和区间首尾，缩小范围可查看更密集的读数。</p>
      </details>
    </section>
    """
  end

  defp reading(assigns) do
    ~H"""
    <span><i class="trend-dot"></i><%= if @field == :pack_voltage, do: "整包电压", else: name(@field) %></span>
    <%= if @reading && is_number(@reading.value) do %>
      <strong><%= amount(@field, @reading.value) %></strong>
      <small title={sample_time(@reading.measured_at)}>
        <b :if={@reading.fresh?}>当前</b><%= if !@reading.fresh?, do: "最近" %>
        <time datetime={DateTime.to_iso8601(@reading.measured_at)}><%= clock(
          @reading.measured_at,
          "%m-%d %H:%M:%S"
        ) %></time>
      </small>
    <% else %>
      <strong>—</strong>
      <small>等待有效采样</small>
    <% end %>
    """
  end

  defp graph(assigns) do
    items = Enum.map(assigns.fields, &assigns.series[&1])
    # Segment boundaries were determined on the raw series, before any
    # reduction. Two retained endpoints can legitimately be far apart.
    layers =
      items
      |> Enum.map(& &1.points)
      |> LineChart.series_geometry(:infinity)
      |> Enum.zip_with(assigns.fields, fn layer, key ->
        Map.merge(layer, %{class: "series-#{key}", key: key})
      end)

    samples = for layer <- layers, point <- layer.points, do: Map.put(point, :key, layer.key)

    points =
      samples
      |> Enum.sort_by(& &1.time)
      |> Enum.chunk_by(& &1.period)
      |> Enum.flat_map(&format_points/1)

    {low, high} = Enum.min_max_by(samples, & &1.value, fn -> {nil, nil} end)

    ticks =
      if low && low.value != high.value,
        do: [{"最高", high}, {"最低", low}],
        else: [{"最高 / 最低", high}]

    assigns =
      assign(assigns,
        layers: layers,
        points: points,
        ticks: ticks,
        latest: List.last(points),
        dates: endpoint_dates(samples),
        count: Enum.reduce(items, 0, &(&1.count + &2)),
        reduced?: Enum.any?(items, & &1.reduced?)
      )

    ~H"""
    <section
      id={@id}
      class="trend-plot"
      phx-hook="LineChart"
      data-chart-context={@context}
      data-points={Jason.encode!(@points)}
    >
      <h4 id={@id <> "-title"} class="is-sr-only"><%= @title %>历史曲线</h4>
      <%= if @latest do %>
        <div class="trend-plot__readout" aria-live="polite" aria-atomic="true">
          <span data-chart-label><%= @latest.label %></span>
          <strong data-chart-value><%= @latest.formatted %></strong>
        </div>
        <div class="trend-plot__body">
          <div class="trend-plot__scale">
            <span :for={{text, point} <- @ticks} style={"top: #{point.y/2}%"}>
              <%= text %><b><%= number(point.key, point.value) %></b>
            </span>
          </div>
          <LineChart.plot
            id={@id}
            points={@points}
            series={@layers}
            chart={hd(@layers)}
            details
            grid={grid(@ticks)}
          />
          <div class="trend-plot__dates" aria-hidden="true">
            <span :for={date <- @dates}><%= date %></span>
          </div>
        </div>
        <div class="trend-plot__footer">
          <span id={@id <> "-help"}>
            <%= @count %> 笔<%= if @reduced?, do: " · 保留极值" %>
            <%= if length(@dates) == 1, do: " · 仅一个采样时刻", else: " · 悬停或滑动查看" %>
          </span>
          <div :if={length(@points) > 1} class="cell-trend__steps" data-chart-steps>
            <button type="button" data-chart-prev aria-label={"上一笔" <> @title}>
              <i class="mdi mdi-chevron-left" aria-hidden="true"></i>
            </button>
            <span data-chart-index><%= length(@points) %> / <%= length(@points) %></span>
            <button type="button" data-chart-next aria-label={"下一笔" <> @title} aria-disabled="true">
              <i class="mdi mdi-chevron-right" aria-hidden="true"></i>
            </button>
          </div>
        </div>
      <% else %>
        <p class="trend-plot__empty">
          <i class="mdi mdi-chart-line" aria-hidden="true"></i>
          所选时段没有<%= @title %>采样 <small>可换个时段，或等待车辆上报。</small>
        </p>
      <% end %>
    </section>
    """
  end

  defp grid(ticks) do
    lines = if length(ticks) > 1, do: [50, 100, 150], else: [0, 50, 150, 200]
    Enum.map_join(lines ++ Enum.map(ticks, fn {_, p} -> p.y end), " ", &"M0 #{&1}H720")
  end

  # Only exact contemporaries are shown together. Never substitute a nearby
  # reading from another series or copy a source record into browser data.
  defp format_points(same_time) do
    for p <- same_time do
      others =
        for other <- same_time,
            other.key != p.key,
            do: "#{name(other.key)} #{amount(other.key, other.value)}"

      source = if p.source == :record, do: "历史记录", else: "车辆上报"

      %{
        x: p.x,
        y: p.y,
        time: p.time,
        series: p.key,
        label: sample_time(p.period),
        formatted: "#{name(p.key)} #{amount(p.key, p.value)}",
        details: Enum.join(others ++ [source], "\n")
      }
    end
  end

  defp endpoint_dates([]), do: []

  defp endpoint_dates(samples) do
    {first, last} = Enum.min_max_by(samples, & &1.time)
    format = if last.time - first.time < 86_400, do: "%m-%d %H:%M:%S", else: "%Y-%m-%d"
    [first.period, last.period] |> Enum.uniq() |> Enum.map(&clock(&1, format))
  end

  defp name(key), do: Map.fetch!(@labels, key)

  defp clock(date, fmt),
    do: date |> DateTime.shift_zone!("Asia/Shanghai") |> Calendar.strftime(fmt)

  defp number(key, value) when key == :pack_voltage or key in @tires, do: format_number(value, 2)
  defp number(_, value), do: format_number(value, 1)

  defp tire_spread(readings) do
    items = for key <- @tires, reading = readings[key], is_number(reading.value), do: reading

    if length(items) == 4 and length(Enum.uniq_by(items, & &1.measured_at)) == 1 do
      {low, high} = items |> Enum.map(& &1.value) |> Enum.min_max()
      format_number(high - low, 2) <> " bar"
    end
  end

  defp amount(key, value) when key in @tires, do: number(key, value) <> " bar"

  defp amount(key, value),
    do: number(key, value) <> if(key == :pack_voltage, do: " V", else: " °C")

  defp amplitude(%{count: count}) when count < 2, do: "—"
  defp amplitude(series), do: amount(:pack_voltage, series.high.value - series.low.value)
end
