defmodule TeslaMateWeb.PlatformComponents do
  use Phoenix.Component

  alias TeslaMate.Fleet

  attr :title, :string, required: true
  attr :value, :string, required: true
  attr :hint, :string, default: nil
  attr :icon, :string, default: "chart-box-outline"
  attr :tone, :string, default: "blue"

  def metric_card(assigns) do
    ~H"""
    <article class={"metric-card metric-card--#{@tone}"}>
      <div class="metric-card__icon" aria-hidden="true"><i class={"mdi mdi-#{@icon}"}></i></div>
      <div class="metric-card__body">
        <p class="metric-card__label"><%= @title %></p>
        <p class="metric-card__value"><%= @value %></p>
        <p :if={@hint} class="metric-card__hint"><%= @hint %></p>
      </div>
    </article>
    """
  end

  attr :cars, :list, required: true
  attr :current_car, :any, default: nil

  def vehicle_picker(assigns) do
    ~H"""
    <form
      class="vehicle-picker"
      id="vehicle-picker"
      phx-hook="VehiclePicker"
      phx-auto-recover="ignore"
      data-current-car={@current_car && @current_car.id}
      phx-change="select_vehicle"
    >
      <label for="vehicle-picker-id">当前车辆</label>
      <div class="select is-fullwidth">
        <select id="vehicle-picker-id" name="vehicle[id]" aria-label="选择车辆">
          <option
            :for={car <- @cars}
            value={car.id}
            selected={@current_car && car.id == @current_car.id}
          >
            <%= Fleet.vehicle_label(car) %> · VIN <%= Fleet.vin_suffix(car) %>
          </option>
        </select>
      </div>
    </form>
    """
  end

  attr :days, :integer, required: true
  attr :options, :list, default: [{"7 天", 7}, {"30 天", 30}, {"90 天", 90}, {"1 年", 365}]

  def range_picker(assigns) do
    ~H"""
    <div class="range-picker" role="group" aria-label="统计时间范围">
      <button
        :for={{label, value} <- @options}
        aria-pressed={to_string(@days == value)}
        type="button"
        class={if @days == value, do: "is-active", else: nil}
        phx-click="select_range"
        phx-value-days={value}
      >
        <%= label %>
      </button>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :value, :integer, default: nil
  attr :hint, :string, default: nil

  def score_card(assigns) do
    value = assigns.value || 0
    assigns = assign(assigns, safe_value: value)

    ~H"""
    <article class="score-card">
      <div class="score-ring" style={"--score: #{@safe_value}"}>
        <strong><%= @value || "—" %></strong><span :if={@value}>分</span>
      </div>
      <div>
        <h3><%= @label %></h3>
        <p :if={@hint}><%= @hint %></p>
      </div>
    </article>
    """
  end

  attr :admin, :boolean, default: false

  def no_vehicle(assigns) do
    ~H"""
    <section class="empty-state">
      <div class="empty-state__icon"><i class="mdi mdi-car-key"></i></div>
      <h2>尚未绑定车辆</h2>
      <p :if={!@admin}>请输入管理员发放的一次性车辆认领码。仅凭 VIN 无法绑定车辆。</p>
      <p :if={@admin}>采集器还没有发现车辆，请先在“系统管理”中连接 Tesla 账号。</p>
      <.link navigate="/vehicles" class="button is-primary">前往车辆中心</.link>
    </section>
    """
  end

  def format_number(nil, _precision), do: "—"

  def format_number(%Decimal{} = value, precision),
    do: value |> Decimal.to_float() |> format_number(precision)

  def format_number(value, precision) when is_integer(value),
    do: format_number(value * 1.0, precision)

  def format_number(value, precision) when is_float(value) do
    :erlang.float_to_binary(value, decimals: precision)
  end

  def format_number(_, _), do: "—"

  def distance(value), do: unit(value, 1, " km")
  def energy(value, precision \\ 1), do: unit(value, precision, " kWh")
  def consumption(value), do: unit(value, 1, " Wh/km")
  def money(value), do: if(value in [nil, ""], do: "—", else: "¥#{format_number(value, 2)}")
  def percentage(value), do: unit(value, 1, "%")
  def temperature(value), do: unit(value, 1, " °C")
  def pressure(value), do: unit(value, 2, " bar")

  def ratio_percentage(nil), do: "—"
  def ratio_percentage(value), do: percentage(number(value) * 100)

  def divide(nil, _denominator), do: nil
  def divide(_numerator, denominator) when denominator in [nil, 0, 0.0], do: nil

  def divide(numerator, denominator) do
    denominator = number(denominator)
    if denominator > 0, do: number(numerator) / denominator, else: nil
  end

  def duration(nil), do: "—"

  def duration(minutes) do
    total = round(number(minutes))
    hours = div(total, 60)
    rest = rem(total, 60)

    cond do
      hours > 0 and rest > 0 -> "#{hours} 小时 #{rest} 分"
      hours > 0 -> "#{hours} 小时"
      true -> "#{rest} 分钟"
    end
  end

  def date_time(nil), do: "—"

  def date_time(%DateTime{} = value) do
    value
    |> DateTime.shift_zone!("Asia/Shanghai")
    |> Calendar.strftime("%Y-%m-%d %H:%M")
  end

  def date_time(%NaiveDateTime{} = value) do
    value |> DateTime.from_naive!("Etc/UTC") |> date_time()
  end

  def sample_time(%DateTime{} = at, format \\ "%Y-%m-%d %H:%M:%S") do
    local = DateTime.shift_zone!(at, "Asia/Shanghai")
    {microseconds, _} = local.microsecond
    ms = microseconds |> div(1000) |> Integer.to_string() |> String.pad_leading(3, "0")
    Calendar.strftime(local, format) <> "." <> ms
  end

  def telemetry_time(report) do
    [report.live && report.live.data_updated_at, report.position && report.position.date]
    |> Enum.filter(&match?(%DateTime{}, &1))
    |> Enum.max_by(&DateTime.to_unix(&1, :millisecond), fn -> nil end)
  end

  def latest_sample(report) do
    [
      telemetry_time(report)
      | Enum.map(Map.get(report, :signals, %{}), fn {_, signal} -> signal.at end)
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.max(DateTime, fn -> nil end)
  end

  def tyre_readings(report) do
    stored = report.pressures

    Enum.reduce(
      [
        fl: :tpms_pressure_fl,
        fr: :tpms_pressure_fr,
        rl: :tpms_pressure_rl,
        rr: :tpms_pressure_rr
      ],
      stored,
      fn {wheel, key}, acc ->
        with %{value: n, at: at} when is_number(n) <- report.signals[key],
             true <-
               is_nil(stored[wheel]) or is_nil(stored[:measured_at]) or
                 DateTime.compare(at, stored.measured_at) != :lt do
          stamp =
            if is_nil(acc[:measured_at]) or DateTime.after?(at, acc.measured_at),
              do: at,
              else: acc.measured_at

          acc |> Map.put(wheel, n) |> Map.put(:measured_at, stamp)
        else
          _ -> acc
        end
      end
    )
  end

  attr :reconnect, :boolean, required: true

  def collection_alert(assigns) do
    ~H"""
    <p :if={@reconnect} class="drive-notice" role="alert">
      Tesla 访问凭据续期失败，暂时无法从云端更新行程和车辆状态。车辆上报和历史记录仍可查看。 <a href="/tesla-account#permissions">重新授权</a>
    </p>
    """
  end

  @doc "Compare speed by measurement time. A parked or resting observation wins ties."
  def speed_sample(report, now) do
    live = report.live
    position = report.position

    snapshots =
      if snapshot_fresh?(report, now) do
        [
          {live.data_updated_at, live.speed, :collector},
          {position && position.date, position && position.speed, :position}
        ]
      else
        []
      end

    signal = get_in(report, [:signals, :speed])
    rows = if signal, do: [{signal.at, signal.value, :telemetry} | snapshots], else: snapshots

    rows
    |> Enum.filter(fn {at, value, _} ->
      match?(%DateTime{}, at) and is_number(value) and value >= 0 and value <= 403 and
        DateTime.diff(now, at, :millisecond) in -5000..14999
    end)
    |> Enum.max_by(fn {at, _, _} -> at end, DateTime, fn -> nil end)
    |> case do
      {at, value, source} ->
        unless superseded?(report, at, value), do: %{at: at, value: value, source: source}

      nil ->
        nil
    end
  end

  defp superseded?(report, at, value) do
    cloud = get_in(report, [:motion, :cloud])
    disconnected = get_in(report, [:motion, :disconnected])
    bms = get_in(report, [:signals, :bms_state])
    gear = get_in(report, [:signals, :shift_state])
    live = report.live

    cond do
      disconnected && DateTime.to_unix(disconnected) >= DateTime.to_unix(at) ->
        true

      cloud && cloud.state in ["asleep", "offline"] && not DateTime.before?(cloud.at, at) ->
        true

      bms && bms.value == "BMSStateStandby" && not DateTime.before?(bms.at, at) ->
        true

      value == 0 ->
        false

      gear && gear.value == "P" && not DateTime.before?(gear.at, at) ->
        true

      live && live.shift_state == "P" && live.data_updated_at &&
          not DateTime.before?(live.data_updated_at, at) ->
        true

      true ->
        false
    end
  end

  def speed_caption(%{source: source, at: at}) do
    name = if source == :telemetry, do: "车辆上报", else: "行程采样"
    "#{name} · #{at |> DateTime.shift_zone!("Asia/Shanghai") |> Calendar.strftime("%H:%M:%S")}"
  end

  def speed_caption(_), do: "等待新车速"

  def signal_current?(report, key, now) do
    case get_in(report, [:signals, key]) do
      %{at: %DateTime{} = at} -> DateTime.diff(now, at) in -5..30
      _ -> false
    end
  end

  def snapshot_fresh?(report, now) do
    with %{healthy: true, state: state} <- report.live,
         true <- state in [:online, :driving, :charging],
         %DateTime{} = date <- telemetry_time(report) do
      DateTime.diff(now, date) in -5..30
    else
      _ -> false
    end
  end

  # Restored collector summaries may predate the most recent persisted sample.
  # Preserve legitimate zero and false values and never render :unknown as data.
  def snapshot_value(report, key) do
    value = stored_value(report, key)
    observed = telemetry_time(report)

    case get_in(report, [:signals, key]) do
      %{at: at, value: n} ->
        if is_nil(value) or is_nil(observed) or DateTime.compare(at, observed) != :lt,
          do: n,
          else: value

      _ ->
        value
    end
  end

  defp stored_value(report, key) do
    live = report.live && Map.get(report.live, key)
    stored = report.position && Map.get(report.position, key)
    timestamp = report.live && report.live.data_updated_at

    cond do
      live in [nil, :unknown] -> stored
      is_nil(stored) -> live
      is_nil(timestamp) or DateTime.compare(report.position.date, timestamp) == :gt -> stored
      true -> live
    end
  end

  def motion_label(_report, %{value: speed}) when speed > 0, do: "行驶中"
  def motion_label(_report, %{value: speed}) when speed == 0, do: "车辆静止"
  def motion_label(report, _), do: snapshot_label(report)

  def snapshot_label(%{live: %{checking_activity: true}}), do: "正在确认在线"

  def snapshot_label(%{live: %{healthy: true, state: state}})
      when state not in [:start, :unavailable], do: state_label(state)

  def snapshot_label(%{motion: %{cloud: %{state: state, at: at}}} = report) do
    if report.state && DateTime.after?(report.state.start_date, at) do
      snapshot_label(Map.delete(report, :motion))
    else
      label = %{"online" => "在线", "asleep" => "休眠", "offline" => "离线"}[state]

      if DateTime.diff(DateTime.utc_now(), at) in 0..210,
        do: "云端 · " <> label,
        else: "上次记录 · " <> label
    end
  end

  def snapshot_label(%{state: %{state: state}}), do: "上次记录 · " <> state_label(state)
  def snapshot_label(_), do: "暂无实时状态"

  def state_label(nil), do: "未知"
  def state_label(%{checking_activity: true}), do: "正在确认在线"
  def state_label(%{state: state}), do: state_label(state)
  def state_label(:online), do: "在线"
  def state_label(:offline), do: "离线"
  def state_label(:asleep), do: "休眠"
  def state_label(:driving), do: "行驶中"
  def state_label(:charging), do: "充电中"
  def state_label(:updating), do: "更新中"
  def state_label(:suspended), do: "准备休眠"
  def state_label(:unavailable), do: "暂不可用"
  def state_label(value) when is_binary(value), do: value
  def state_label(_), do: "未知"

  def claim_status(%{claimed_at: claimed_at}) when not is_nil(claimed_at), do: "已使用"
  def claim_status(%{revoked_at: revoked_at}) when not is_nil(revoked_at), do: "已撤销"

  def claim_status(%{expires_at: expires_at}) do
    if DateTime.compare(expires_at, DateTime.utc_now()) == :gt, do: "可用", else: "已过期"
  end

  @audit_actions [
    {"user_registered", "用户注册"},
    {"user_logged_in", "用户登录"},
    {"administrator_bootstrapped", "创建或重置管理员"},
    {"registration_policy_changed", "更改注册规则"},
    {"password_changed", "修改密码"},
    {"user_access_updated", "更新账号状态"},
    {"vehicle_access_granted", "授予车辆权限"},
    {"vehicle_access_revoked", "撤销车辆权限"},
    {"vehicle_access_relinquished", "用户解除车辆绑定"},
    {"vehicle_claim_created", "创建车辆认领码"},
    {"vehicle_claim_redeemed", "使用车辆认领码"},
    {"vehicle_claim_revoked", "撤销车辆认领码"},
    {"account_deletion_requested", "申请账号注销"},
    {"account_deletion_cancelled", "登录取消账号注销"},
    {"account_deleted", "删除账号并保留车辆历史"}
  ]

  def audit_actions, do: @audit_actions

  for {action, label} <- @audit_actions do
    def audit_action_label(unquote(action)), do: unquote(label)
  end

  def audit_action_label(action), do: action

  def location_label(record) do
    cond do
      is_nil(record) -> "未知位置"
      Map.get(record, :end_geofence) -> Fleet.address_label(record.end_geofence)
      Map.get(record, :end_address) -> Fleet.address_label(record.end_address)
      Map.get(record, :geofence) -> Fleet.address_label(record.geofence)
      Map.get(record, :address) -> Fleet.address_label(record.address)
      true -> Fleet.address_label(record)
    end
  end

  defp unit(nil, _precision, _suffix), do: "—"
  defp unit(value, precision, suffix), do: format_number(value, precision) <> suffix

  defp number(nil), do: 0.0
  defp number(%Decimal{} = value), do: Decimal.to_float(value)
  defp number(value) when is_integer(value), do: value * 1.0
  defp number(value) when is_float(value), do: value
  defp number(_), do: 0.0
end
