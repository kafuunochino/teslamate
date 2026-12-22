defmodule TeslaMate.TeslaFleet.Activity do
  @moduledoc """
  Durable evidence for investigating parked activity. Store fixed event codes
  and a small set of supporting preconditioning measurements. Connectivity, power and sleep are distinct signals.
  """
  import Ecto.Query
  alias TeslaMate.{Log.Car, Repo, TeslaFleet}

  alias TeslaMate.TeslaFleet.Preconditioning
  @climate Preconditioning.kinds()

  @connection %{"CONNECTED" => "connected", "DISCONNECTED" => "disconnected"}
  @fields %{
    {"BMSState", "BMSStateDrive"} => "drive",
    {"BMSState", "BMSStateCharge"} => "charge",
    {"BMSState", "BMSStateStandby"} => "standby",
    {"BMSState", "BMSStateSupport"} => "support",
    {"DriverSeatOccupied", true} => "presence",
    {"DriverPresence", true} => "presence",
    {"Locked", false} => "unlocked",
    {"Locked", true} => "locked",
    {"SentryMode", true} => "sentry",
    {"SentryMode", "SentryModeStateArmed"} => "sentry",
    {"SentryMode", "SentryModeStatePanic"} => "alarm",
    {"BatteryHeaterOn", true} => "battery_heat"
  }

  @labels %{
    "connected" => "车辆接入遥测",
    "disconnected" => "遥测连接断开",
    "online" => "采集器记录上线",
    "offline" => "采集器记录离线",
    "sleep" => "采集器记录休眠",
    "drive" => "电池进入驱动状态",
    "driving" => "行程开始",
    "charging" => "检测到充电",
    "charge" => "电池进入充电状态",
    "standby" => "电池待机",
    "support" => "电池辅助供电",
    "battery_heat" => "电池加热开启",
    "climate" => "预调温处于开启状态",
    "climate_end" => "预调温处于关闭状态",
    "sentry" => "哨兵模式布防",
    "alarm" => "哨兵模式报警",
    "presence" => "检测到乘员",
    "doors" => "检测到车门打开",
    "locked" => "车辆上锁",
    "unlocked" => "车辆解锁",
    "power" => "检测到用电",
    "manual_resume" => "手动恢复采集",
    "manual_suspend" => "手动暂停采集",
    "probe_start" => "状态显示在线，开始轻量检查",
    "probe_timeout" => "旧版流连接超时后放行",
    "probe_subsystem" => "无有效功率，暂缓读取详情",
    "probe_confirmed" => "旧版收到数值功率，允许读取详情",
    "probe_inactive" => "未检测到持续活动",
    "probe_stream" => "流数据确认行驶或充电",
    "probe_window" => "连续在线达到等待时长",
    "probe_immediate" => "设置为零等待",
    "probe_telemetry" => "遥测确认行驶或充电",
    "probe_asleep" => "回到休眠，未读详情",
    "probe_offline" => "转为离线，未读详情",
    "probe_interrupted" => "在线检查中断",
    "probe_rate_limited" => "请求限流，延后检查",
    "stream_offline" => "流连接报告离线",
    "idle_suspend" => "静置，暂停采集",
    "suspend_extend" => "继续等待休眠",
    "capture_start" => "车辆活动信号触发采集",
    "capture_end" => "主动采集已停止",
    "capture_tail" => "车辆已停止，进入 60 秒收尾",
    "capture_offline" => "车辆已休眠或离线，停止读取",
    "capture_auth" => "Tesla 授权已失效，请重新授权",
    "capture_scope" => "缺少车辆数据或位置权限",
    "capture_limited" => "Tesla 请求限流，暂停 5 分钟",
    "capture_missing" => "车辆详情缺失或已过期",
    "capture_network" => "Tesla 服务暂时不可用，稍后重试",
    "capture_unavailable" => "车辆暂时无法连接，已停止读取",
    "capture_blocked" => "权限、限流或连接异常，停止读取",
    "motion_pending" => "已安排同步车速与挡位订阅",
    "motion_ready" => "云端已有车速与挡位订阅",
    "motion_sent" => "已提交车速与挡位订阅，等待车辆同步",
    "motion_check" => "车速订阅未确认，请到 Tesla 连接检查接收器与钥匙",
    "collector_on" => "已开启主动采集",
    "collector_off" => "已切换为仅接收遥测"
  }
  @sources %{"legacy" => "旧版日志", "collector" => "主动采集", "telemetry" => "车辆上报", "local" => "本站设置"}
  @probe_outcomes ~w(stream window immediate telemetry asleep offline interrupted rate_limited)a

  def ingest(vin, payload) when is_binary(payload) and byte_size(payload) <= 2048 do
    with {:ok, %{"Status" => status, "CreatedAt" => at}} when is_binary(at) <-
           Jason.decode(payload),
         kind when is_binary(kind) <- @connection[status],
         {:ok, date, _} <- DateTime.from_iso8601(at),
         true <- DateTime.diff(DateTime.utc_now(), date) in -60..7_776_000,
         :ok <- TeslaFleet.known_vehicle(vin),
         id when is_integer(id) <- Repo.one(from c in Car, where: c.vin == ^vin, select: c.id) do
      if kind == "disconnected",
        do: TeslaMate.Vehicles.ActivityWindow.notify(id, :disconnected, date)

      record(id, kind, "telemetry", date)
      TeslaMate.TeslaFleet.Motion.notify(id, kind)
      :ok
    else
      _ -> :ignored
    end
  end

  def ingest(_, _), do: :ignored

  def signal(id, field, value, date, received) do
    Preconditioning.record(id, field, value, date, received)
    if kind = @fields[{field, value}], do: record(id, kind, "telemetry", date)
  end

  def probe(%{deps: %{log: TeslaMate.Log}, car: %{id: id}, import?: false}, outcome)
      when outcome in @probe_outcomes or outcome == :start do
    record(id, "probe_#{outcome}", "collector")
  end

  def probe(_, _), do: :ok

  def record(id, kind, source, date \\ DateTime.utc_now())
      when is_integer(id) and
             is_map_key(@labels, kind) and is_map_key(@sources, source) do
    entry = %{car_id: id, kind: kind, source: source, occurred_at: date}
    Repo.insert_all("fleet_events", [entry], prefix: "private", on_conflict: :nothing)
    :ok
  end

  # The legacy importer receives timestamps and fixed event codes from the
  # operator's filtered export, never a raw Docker log.
  def import_legacy(car_id, rows) when is_list(rows) and length(rows) <= 100_000 do
    entries =
      for [stamp, kind] <- rows,
          is_binary(stamp) and is_map_key(@labels, kind),
          {:ok, at, _} <- [DateTime.from_iso8601(stamp)] do
        %{car_id: car_id, occurred_at: at, kind: kind, source: "legacy"}
      end

    entries
    |> Enum.chunk_every(500)
    |> Enum.reduce(0, fn rows, total ->
      {n, _} = Repo.insert_all("fleet_events", rows, prefix: "private", on_conflict: :nothing)
      n + total
    end)
  end

  @filters [
    {"all", "全部线索"},
    {"wake", "本站唤醒请求"},
    {"collector", "主动采集"},
    {"telemetry", "车辆上报"},
    {"climate", "预调温"},
    {"local", "读取与设置"},
    {"legacy", "旧版日志"}
  ]

  def filters, do: @filters

  defp evidence(car_id, since) do
    actions =
      from a in "fleet_actions",
        prefix: "private",
        where:
          a.car_id == ^car_id and a.inserted_at >= ^since and
            a.operation in ["wake_up", "vehicle_data", "vehicle_data_cached"],
        select: %{
          at: type(a.inserted_at, :utc_datetime_usec),
          kind: a.operation,
          source: fragment("CASE WHEN ? = 'wake_up' THEN 'wake' ELSE 'local' END", a.operation),
          state: a.state,
          detail: type(fragment("NULL::jsonb"), :map)
        }

    events =
      from e in "fleet_events",
        prefix: "private",
        where: e.car_id == ^car_id and e.occurred_at >= ^since,
        select: %{
          at: type(e.occurred_at, :utc_datetime_usec),
          kind: e.kind,
          source: e.source,
          state: type(fragment("NULL::varchar"), :string),
          detail: type(e.detail, :map)
        }

    from(event in subquery(union_all(events, ^actions)))
  end

  def overview(car_id, since, filter, page, until \\ nil) do
    rows = evidence(car_id, since)
    rows = if until, do: where(rows, [e], e.at < ^until), else: rows

    by_source =
      Repo.all(
        from e in rows,
          group_by: e.source,
          select: {e.source, count(), filter(count(), e.kind in @climate)}
      )

    counts = for {source, n, _} <- by_source, into: %{}, do: {source, n}
    counts = Map.put(counts, "all", Enum.sum(Map.values(counts)))

    counts =
      case List.keyfind(by_source, "telemetry", 0) do
        {_, _, n} when n > 0 -> Map.put(counts, "climate", n)
        _ -> counts
      end

    pages = max(1, ceil(Map.get(counts, filter, 0) / 24))
    page = min(max(page, 1), pages)

    rows =
      case filter do
        "all" -> rows
        "climate" -> where(rows, [e], e.source == "telemetry" and e.kind in @climate)
        _ -> where(rows, [e], e.source == ^filter)
      end

    %{counts: counts, pages: pages, page: page, rows: list(rows, car_id, 24, (page - 1) * 24)}
  end

  def timeline(car_id, since, limit \\ 40), do: list(evidence(car_id, since), car_id, limit, 0)

  defp list(query, car_id, limit, offset) do
    page =
      from e in query,
        order_by: [desc: e.at, asc: e.kind, asc: e.source],
        offset: ^offset,
        limit: ^limit,
        select: e

    page
    |> Preconditioning.with_previous(car_id)
    |> Repo.all()
    |> Enum.map(fn {event, previous, connection} ->
      event |> label() |> Preconditioning.describe(previous, connection) |> Map.delete(:detail)
    end)
  end

  defp label(%{state: nil} = event) do
    Map.merge(event, %{label: @labels[event.kind], origin: @sources[event.source]})
  end

  defp label(action) do
    name =
      %{"wake_up" => "请求唤醒", "vehicle_data" => "请求实时详情", "vehicle_data_cached" => "读取云端缓存"}[
        action.kind
      ]

    result =
      case action.state do
        "ok" -> "已受理"
        "failed" -> "未成功"
        _ -> "结果待确认"
      end

    Map.merge(action, %{label: name <> " · " <> result, origin: "本站操作"})
  end
end
