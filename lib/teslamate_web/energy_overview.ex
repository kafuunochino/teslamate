defmodule TeslaMateWeb.EnergyOverview do
  @moduledoc false
  use Phoenix.Component
  use TeslaMateWeb, :verified_routes
  alias TeslaMate.BatteryData
  import TeslaMateWeb.PlatformComponents

  attr :report, :map, required: true
  attr :mode, :atom, required: true

  def summary(assigns) do
    data = assigns.report.battery_data
    level = BatteryData.get(data, :battery_level)
    soc = level && valid_level(level.value)

    charging =
      match?(%{fresh?: true, value: "Charging"}, data[:charging_state]) ||
        match?(%{fresh?: true, value: "BMSStateCharge"}, data[:bms_state])

    assigns = assign(assigns, data: data, level: level, soc: soc, charging: charging)

    ~H"""
    <section id="energy-overview" class="energy-overview">
      <div class="pack-panel">
        <div class="pack-status">
          <span>
            <i class={if @charging, do: "mdi mdi-lightning-bolt", else: "mdi mdi-battery-high"}></i>
            <%= if @charging, do: "正在充电", else: "电池电量" %>
          </span>
          <strong>
            <%= if @soc, do: format_number(@soc, if(@soc == round(@soc), do: 0, else: 1)), else: "—" %><small :if={
              @soc
            }>%</small>
          </strong>
          <small :if={@level && @soc}>
            <%= if @level.fresh?, do: "采集于", else: "上次记录" %>
            <time><%= date_time(@level.measured_at) %></time>
          </small>
          <small :if={is_nil(@soc)}>暂无电量读数</small>
        </div>
        <.pack soc={@soc} />
      </div>
      <div class="data-card energy-side">
        <div class="data-card__header">
          <h2><%= if @mode == :battery, do: "续航参考", else: "充电记录" %></h2>
          <.link :if={@mode == :battery} navigate={~p"/charging?car=#{@report.car.id}"}>查看充电 ↗</.link>
          <.link :if={@mode == :charging} navigate={~p"/battery?car=#{@report.car.id}"}>电池趋势 ↗</.link>
        </div>
        <%= if @mode == :battery do %>
          <% ranges = [
            {"额定", @data[:rated_battery_range_km]},
            {"预计", @data[:est_battery_range_km]},
            {"理想", @data[:ideal_battery_range_km]}
          ] %>
          <% scale = ranges |> Enum.map(fn {_, value} -> km(value) end) |> Enum.max() |> max(1) %>
          <div class="energy-ranges">
            <div :for={{name, range} <- ranges}>
              <span><%= name %></span>
              <div><i style={"width: #{km(range) / scale * 100}%"}></i></div>
              <strong><%= distance(range && range.value) %></strong>
            </div>
          </div>
          <p>各项独立采样，下方可查看对应时间。</p>
        <% else %>
          <div class="energy-ledger">
            <div>
              <span>已记费用</span><strong><%= if @report.stats.cost_count > 0,
                do: money(@report.stats.cost),
                else: "—" %></strong>
            </div>
            <div><span>待补费用</span><strong><%= @report.stats.unpriced_count %> 次</strong></div>
            <a href="#charge-list" class="button">查看明细 <i class="mdi mdi-arrow-down"></i></a>
          </div>
          <p>按下方时间与筛选条件统计，进行中的充电不计入待补费用。</p>
        <% end %>
      </div>
    </section>
    """
  end

  attr :soc, :any, required: true

  defp pack(assigns) do
    ~H"""
    <svg class="battery-pack" viewBox="0 0 392 213" aria-hidden="true">
      <defs>
        <linearGradient id="pack-frame" x1="0" x2=".85" y1="0" y2="1">
          <stop stop-color="#def6f3" /><stop offset=".2" stop-color="#82abae" /><stop
            offset=".8"
            stop-color="#477276"
          /><stop offset="1" stop-color="#b0d3cd" />
        </linearGradient>
        <linearGradient id="pack-front" x1=".4" x2=".46" y1="0" y2="1">
          <stop stop-color="#87adb0" /><stop offset=".65" stop-color="#3f6369" /><stop
            offset="1"
            stop-color="#1c363c"
          />
        </linearGradient>
        <linearGradient id="pack-energy" x1="0" y1=".2" x2="1" y2=".8">
          <stop stop-color="#2eaa93" /><stop offset=".52" stop-color="#54e1b0" /><stop
            offset="1"
            stop-color="#c3ffca"
          />
        </linearGradient>
        <pattern id="pack-grooves" width="11" height="54" patternUnits="userSpaceOnUse">
          <rect width="10" height="53" rx="2" fill="none" stroke="#123b3b" stroke-width="1.5" />
          <path d="M3 4v45" stroke="white" opacity=".25" stroke-width="1.5" />
          <path d="M8 4v45" stroke="#0b3329" opacity=".2" stroke-width="2" />
        </pattern>
      </defs>
      <g transform="matrix(1 -.38 1 .5 14 103)">
        <rect x="-9" y="18" width="251" height="135" rx="12" fill="#001719" opacity=".45" />
        <rect
          y="18"
          width="241"
          height="127"
          rx="10"
          fill="#132e33"
          stroke="#719496"
          stroke-width="1.7"
        />
        <rect x="4" y="10" width="241" height="126" rx="8" fill="url(#pack-front)" />
        <path d="M8 125H238L221 143H-9Z" fill="#729899" stroke="#32565b" stroke-width="2" />
        <path d="M237 4L254 26V142L237 126Z" fill="#184447" />
        <rect
          width="241"
          height="127"
          rx="9"
          fill="url(#pack-frame)"
          stroke="#bcd9db"
          stroke-width="2"
        />
        <rect
          x="6"
          y="5"
          width="229"
          height="117"
          rx="7"
          fill="#123b40"
          stroke="#244e4f"
          stroke-width="2.5"
        />
        <g transform="translate(10 9)">
          <rect width="220" height="108" rx="4" fill="#527171" />
          <rect :if={@soc} width={@soc * 2.2} height="108" rx="4" fill="url(#pack-energy)" />
          <rect width="220" height="108" fill="url(#pack-grooves)" />
          <path d="M0 54H220" stroke="#154447" stroke-width="4" />
          <path d="M-3 55H223" stroke="#c3d7d4" stroke-width="1.3" />
          <path d="M55 0V108M110 0V108M165 0V108" stroke="#143739" stroke-width="3" />
          <path d="M56 0V108M111 0V108M166 0V108" stroke="#adcac8" stroke-width="1.5" />
        </g>
        <g :for={n <- 0..9} transform={"translate(#{n * 24 + 12} 124)"}>
          <circle cx="0" cy="0" r="2.2" fill="#173d43" stroke="#e2f0ec" />
          <circle cx="0" cy="-121" r="2.2" fill="#173d43" stroke="#e2f0ec" />
        </g>
        <path
          d="M-2 67C-16 67 -11 102 -23 103"
          fill="none"
          stroke="#ff913a"
          stroke-width="5"
          stroke-linecap="round"
        />
      </g>
      <path
        d="M156 173L375 90L375 105L157 189Z"
        fill="url(#pack-front)"
        stroke="#638381"
        stroke-width="1.5"
      />
      <path d="M22 111 L156 177V190L22 124Z" fill="#638889" />
      <path d="M22 114L156 181L376 97" fill="none" stroke="#173f44" stroke-width="2" />
      <path
        d="M25 120L151 184M162 184L371 105"
        fill="none"
        stroke="#102f34"
        stroke-width="2"
        stroke-dasharray="4 12"
      />
    </svg>
    """
  end

  attr :levels, :list, required: true
  attr :page, :integer, required: true

  def bands(assigns) do
    days = assigns.levels |> Enum.slice(assigns.page * 28, 28) |> Enum.reverse()
    assigns = assign(assigns, days: days, more: (assigns.page + 1) * 28 < length(assigns.levels))

    ~H"""
    <section class="data-card level-bands" id="battery-levels" phx-hook="DistanceHistory">
      <div class="data-card__header">
        <div>
          <p class="section-kicker">北京时间 · 每日最低至最高</p>
          <h2>电量使用区间</h2>
        </div>
        <div class="band-actions">
          <button
            type="button"
            class="button"
            phx-click="previous_levels"
            disabled={!@more}
            aria-label="更早的记录"
          >
            <i class="mdi mdi-chevron-left"></i>
          </button>
          <button
            type="button"
            class="button"
            phx-click="next_levels"
            disabled={@page == 0}
            aria-label="较新的记录"
          >
            <i class="mdi mdi-chevron-right"></i>
          </button>
        </div>
      </div>
      <div class="level-readout" aria-live="polite" data-bar-readout>
        <%= if hd(@days).period == List.last(@days).period,
          do: label(hd(@days)),
          else: "#{hd(@days).period} 至 #{List.last(@days).period}" %>
      </div>
      <div class="level-plot">
        <div class="level-scale"><span :for={n <- [100, 75, 50, 25, 0]}><%= n %>%</span></div>
        <div class="level-columns">
          <button
            :for={{day, i} <- Enum.with_index(@days)}
            type="button"
            data-day={day.period}
            aria-label={label(day)}
          >
            <i :if={day.low} style={"bottom: #{day.low}%;height: #{day.high - day.low}%"}></i>
            <small :if={rem(i, label_step(length(@days))) == 0}>
              <%= Calendar.strftime(day.period, "%m/%d") %>
            </small>
          </button>
        </div>
      </div>
      <p class="session-chart__note">点选日期查看行车和充电时记录的显示电量范围。单一读数显示为短线，无记录日期留空。首尾两天可能只有部分时段。</p>
    </section>
    """
  end

  defp label(%{period: day, low: nil}), do: "#{day} · 无电量记录"
  defp label(%{period: day, low: low, high: high}), do: "#{day} · #{low}% 至 #{high}%"
  defp label_step(size), do: max(1, ceil(size / 5))
  defp valid_level(value) when is_number(value) and value >= 0 and value <= 100, do: value
  defp valid_level(_), do: nil
  defp km(%{value: %Decimal{} = value}), do: Decimal.to_float(value)
  defp km(%{value: value}) when is_number(value) and value > 0, do: value
  defp km(_), do: 0
end
