defmodule TeslaMateWeb.FleetResult do
  @moduledoc "Bounded, escaped detail rows for a single owner-requested response."
  @labels %{
    "charge_state" => "充电与电池",
    "climate_state" => "座舱温控",
    "drive_state" => "驾驶状态",
    "vehicle_config" => "车辆配置",
    "vehicle_state" => "车身与软件",
    "gui_settings" => "车机偏好",
    "charge_schedule_data" => "充电计划",
    "preconditioning_schedule_data" => "出发计划",
    "vehicle_info" => "车辆固件",
    "key_paired_vins" => "已配对车辆",
    "unpaired_vins" => "未配对车辆",
    "vehicle_command_protocol_required" => "需要签名指令",
    "firmware_version" => "车机版本",
    "fleet_telemetry_version" => "遥测版本",
    "total_number_of_keys" => "钥匙数量",
    "safety_screen_streaming_toggle_enabled" => "允许第三方数据流",
    "discounted_device_data" => "适用数据折扣",
    "synced" => "已同步",
    "limit_reached" => "达到配置上限",
    "key_paired" => "钥匙已配对",
    "result" => "已接受",
    "queued" => "已排队",
    "enabled" => "启用",
    "state" => "状态",
    "status" => "状态",
    "timestamp" => "上报时间",
    "region" => "区域",
    "vin" => "车辆识别码",
    "email" => "电子邮箱",
    "full_name" => "姓名",
    "display_name" => "车辆名称",
    "in_service" => "服务中",
    "access_type" => "访问权限",
    "granular_access" => "共享权限",
    "hide_private" => "隐藏私人位置",
    "color" => "车身颜色",
    "siteLocationName" => "充电站",
    "chargeStartDateTime" => "开始充电",
    "chargeStopDateTime" => "结束充电",
    "totalDue" => "应付金额",
    "netDue" => "实际应付",
    "currencyCode" => "币种",
    "isPaid" => "已支付",
    "billingType" => "结算方式",
    "invoices" => "发票",
    "fees" => "费用",
    "fileName" => "文件名",
    "battery_level" => "电量（%）",
    "usable_battery_level" => "可用电量（%）",
    "battery_range" => "额定续航（英里）",
    "est_battery_range" => "预估续航（英里）",
    "charge_limit_soc" => "充电上限（%）",
    "charge_energy_added" => "已充入（kWh）",
    "charger_power" => "充电功率（kW）",
    "charger_voltage" => "充电电压（V）",
    "charger_actual_current" => "充电电流（A）",
    "charging_state" => "充电状态",
    "charge_port_door_open" => "充电口打开",
    "inside_temp" => "车内温度（°C）",
    "outside_temp" => "车外温度（°C）",
    "driver_temp_setting" => "主驾设定（°C）",
    "passenger_temp_setting" => "副驾设定（°C）",
    "is_climate_on" => "空调开启",
    "is_preconditioning" => "正在预调温",
    "locked" => "已上锁",
    "sentry_mode" => "哨兵模式",
    "car_version" => "软件版本",
    "odometer" => "里程（英里）",
    "latitude" => "纬度",
    "longitude" => "经度",
    "speed" => "速度（英里/小时）",
    "shift_state" => "挡位",
    "power" => "功率（kW）",
    "share_link" => "一次性共享链接",
    "expires_at" => "失效时间",
    "user_id" => "用户 ID",
    "share_user_id" => "驾驶员 ID",
    "service_visit_id" => "服务记录 ID",
    "service_visit_number" => "服务单号",
    "visit_type" => "服务类型",
    "completed_at" => "完成时间",
    "checked_in_at" => "登记时间",
    "work_items" => "维修项目",
    "description" => "说明",
    "energy_site_id" => "能源站点 ID",
    "site_name" => "站点名称",
    "solar_power" => "光伏功率（W）",
    "grid_power" => "电网功率（W）",
    "load_power" => "家庭负载（W）",
    "battery_power" => "电池功率（W）",
    "percentage_charged" => "储能电量（%）",
    "backup_reserve_percent" => "备电比例（%）",
    "name" => "名称",
    "id" => "编号",
    "message" => "消息",
    "data" => "明细",
    "pagination" => "分页",
    "reason" => "原因",
    "title" => "标题",
    "version" => "版本",
    "timestamp_ms" => "时间",
    "config" => "配置",
    "fields" => "上报信号",
    "interval_seconds" => "间隔（秒）",
    "include_fields" => "同步字段"
  }
  @states %{
    "online" => "在线",
    "asleep" => "休眠",
    "offline" => "离线",
    "Charging" => "充电中",
    "Disconnected" => "未插枪",
    "Complete" => "已充满",
    "Stopped" => "已停止",
    "pending" => "等待确认"
  }

  def sections(data) do
    rows = flatten(data, [], 0)
    {items, more} = Enum.split(Enum.take(rows, 1201), 1200)

    groups =
      items
      |> Enum.chunk_by(&elem(&1, 0))
      |> Enum.map(fn [{group, _, _} | _] = rows -> {group, rows} end)

    if more == [], do: groups, else: groups ++ [{"显示范围", [{"", "本次仅显示前 1200 项", "请缩短周期或减少每页数量"}]}]
  end

  defp flatten(data, path, depth) when is_map(data) do
    data
    |> Enum.sort_by(fn {k, _} -> {k != "timestamp", k} end)
    |> Stream.flat_map(fn {k, v} -> flatten(v, path ++ [label(k)], depth + 1) end)
  end

  defp flatten(data, path, depth) when is_list(data) do
    data
    |> Stream.with_index(1)
    |> Stream.flat_map(fn {v, n} -> flatten(v, path ++ ["第 #{n} 项"], depth + 1) end)
  end

  defp flatten(data, path, _) do
    group = if length(path) > 1, do: Enum.drop(path, -1) |> Enum.join(" · "), else: "返回结果"
    key = List.last(path) || "结果"
    [{group, key, format(key, data)}]
  end

  defp label(k), do: @labels[k] || String.replace(k, "_", " ")
  defp format(_, nil), do: "—"
  defp format(_, true), do: "是"
  defp format(_, false), do: "否"

  defp format("上报时间", ts) when is_integer(ts) and ts > 0 do
    case DateTime.from_unix(ts, if(ts > 100_000_000_000, do: :millisecond, else: :second)) do
      {:ok, t} -> TeslaMateWeb.PlatformComponents.date_time(t)
      _ -> "—"
    end
  end

  defp format("车辆识别码", vin) when is_binary(vin), do: "•••• " <> String.slice(vin, -6, 6)
  defp format(_, value), do: @states[value] || to_string(value)
end
