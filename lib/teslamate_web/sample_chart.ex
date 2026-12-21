defmodule TeslaMateWeb.SampleChart do
  @moduledoc false
  use Phoenix.Component

  alias TeslaMate.SampleSeries
  import TeslaMateWeb.PlatformComponents, only: [format_number: 2]

  @metrics %{
    trip: [
      {:speed, "速度", " km/h", 0},
      {:power, "功率", " kW", 0},
      {:elevation, "海拔", " m", 0},
      {:battery_level, "电量", "%", 0}
    ],
    charge: [
      {:charger_power, "充电功率", " kW", 0},
      {:battery_level, "电量", "%", 0},
      {:charge_energy_added, "累计充入", " kWh", 2},
      {:charger_voltage, "电压", " V", 0},
      {:charger_actual_current, "电流", " A", 0},
      {:outside_temp, "车外温度", " °C", 1},
      {:rated_battery_range_km, "额定续航", " km", 1}
    ]
  }

  def build(type, samples) do
    gap = if type == :trip, do: 120, else: 600

    for {key, label, unit, precision} <- @metrics[type],
        rows = SampleSeries.build(samples, key, gap),
        rows != [] do
      {low, high} = rows |> Enum.map(& &1.value) |> Enum.min_max()

      %{
        key: to_string(key),
        label: label,
        unit: unit,
        precision: precision,
        rows: rows,
        low: format_number(low, precision) <> unit,
        high: format_number(high, precision) <> unit
      }
    end
  end

  attr :id, :string, required: true
  attr :series, :list, required: true
  attr :selected, :string, default: nil
  attr :target, :string, default: nil
  attr :count, :integer, required: true

  def chart(assigns) do
    metric = Enum.find(assigns.series, List.first(assigns.series), &(&1.key == assigns.selected))
    assigns = assign(assigns, :metric, metric)

    ~H"""
    <section class="data-card session-chart" id={@id}>
      <div class="data-card__header">
        <h2><%= if @target, do: "行程回放", else: "充电曲线" %></h2>
        <span><%= @count %> 个采样点</span>
      </div>
      <%= if @metric do %>
        <div class="series-options" role="group" aria-label="选择曲线">
          <button
            :for={item <- @series}
            type="button"
            phx-click="metric"
            phx-value-key={item.key}
            aria-pressed={to_string(item.key == @metric.key)}
          >
            <%= item.label %>
          </button>
        </div>
        <TeslaMateWeb.LineChart.chart
          id={@id <> "-plot"}
          title={@metric.label <> " · " <> @metric.low <> " 至 " <> @metric.high}
          rows={@metric.rows}
          period="time"
          unit={@metric.unit}
          precision={@metric.precision}
          max_gap={86_400 * 30}
          zero={@metric.key in ~w(speed power charger_power)}
          target={@target}
          playback
        />
        <p class="session-chart__note">
          <%= if @target, do: "选点可定位轨迹。相邻采样超过 2 分钟时断开。", else: "车端采样，间隔超过 10 分钟时断开。" %>
          <%= if @count > 384, do: "长记录按段保留首尾和峰谷。" %>
          <%= if @metric.key == "power", do: "负值代表能量回收。" %>
        </p>
      <% else %>
        <p class="empty-inline">本次记录没有可绘制的采样，已保留汇总信息。</p>
      <% end %>
    </section>
    """
  end
end
