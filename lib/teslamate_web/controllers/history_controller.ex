defmodule TeslaMateWeb.HistoryController do
  use TeslaMateWeb, :controller

  alias TeslaMate.{Fleet, TripEnergy}
  alias TeslaMateWeb.HistoryComponents
  alias NimbleCSV.RFC4180, as: CSV

  @headers %{
    trips:
      ~w(行程编号 开始时间_北京 结束时间_北京 起点 终点 里程_km 时长_min 净耗电量_kWh 平均能耗_Wh每km 能量来源 最高速度_km每h 上升_m 下降_m 车外均温_℃),
    charging:
      ~w(充电编号 开始时间_北京 结束时间_北京 地点 类型 时长_min 起始电量_% 结束电量_% 充入_kWh 充电侧输入_kWh 交流输入差额_kWh 实付费用_元 电池侧来源 输入来源)
  }

  def trips(conn, params), do: export(conn, :trips, params)
  def charging(conn, params), do: export(conn, :charging, params)

  defp export(conn, type, params) do
    conn = put_resp_header(conn, "cache-control", "private, no-store")

    case Fleet.history(
           conn.assigns.current_user,
           type,
           params["car"],
           params["days"],
           params["kind"]
         ) do
      nil ->
        send_resp(conn, 404, "记录不存在或你没有访问权限")

      rows ->
        lines = Stream.map(rows, fn item -> Enum.map(row(type, item), &cell/1) end)
        body = CSV.dump_to_iodata(Stream.concat([@headers[type]], lines))

        send_download(conn, {:binary, IO.iodata_to_binary(["\uFEFF", body])},
          content_type: "text/csv; charset=utf-8",
          filename: "#{type}-#{Date.utc_today()}.csv"
        )
    end
  end

  defp row(:trips, {drive, energy}) do
    [
      drive.id,
      drive.start_date,
      drive.end_date,
      Fleet.address_label(drive.start_geofence || drive.start_address),
      Fleet.address_label(drive.end_geofence || drive.end_address),
      drive.distance,
      drive.duration_min,
      energy.energy_kwh,
      energy.consumption_wh_km,
      TripEnergy.source_label(energy.source),
      drive.speed_max,
      drive.ascent,
      drive.descent,
      drive.outside_temp_avg
    ]
  end

  defp row(:charging, session) do
    [
      session.id,
      session.start_date,
      session.end_date,
      Fleet.address_label(session.geofence || session.address),
      HistoryComponents.charge_type(session.fast_charger),
      session.duration_min,
      session.start_battery_level,
      session.end_battery_level,
      session.charge_energy_added,
      session.charge_energy_used,
      session.energy.loss_kwh,
      session.cost,
      if(session.charge_energy_added,
        do: if(session.energy.battery_source == :fleet_battery, do: "官方电池侧遥测", else: "车辆会话记录")
      ),
      if(session.charge_energy_used,
        do: if(session.energy.input_source == :fleet_ac, do: "官方交流输入遥测", else: "功率积分估算")
      )
    ]
  end

  defp cell(nil), do: ""

  defp cell(%DateTime{} = t),
    do: t |> DateTime.shift_zone!("Asia/Shanghai") |> Calendar.strftime("%Y-%m-%d %H:%M:%S")

  defp cell(%Decimal{} = d), do: Decimal.to_string(d, :normal)

  defp cell(value) when is_float(value),
    do: :erlang.float_to_binary(value, [:compact, decimals: 6])

  defp cell(value) when is_integer(value), do: to_string(value)

  # CSV quoting protects separators, but a spreadsheet can still interpret a
  # user-supplied geofence or address as a formula. Only escape text cells.
  defp cell(value) when is_binary(value) do
    if Regex.match?(~r/^[\p{Z}\p{C}]*(?:[+=@＝＋－＠-]|\t|\r|\n)/u, value),
      do: "'" <> value,
      else: value
  end
end
