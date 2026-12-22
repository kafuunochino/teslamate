defmodule TeslaMate.TeslaFleet.Preconditioning do
  @moduledoc """
  PreconditioningEnabled is a state sample. An on sample followed by an off
  sample can bound an end across a reconnect. Connection and receipt times
  are never temperature observations. Firmware does not report the initiator.
  """
  import Ecto.Query
  alias TeslaMate.Repo

  # Older releases wrote climate_end for every false sample, including the
  # initial snapshot after a reconnect. Interpret those as observations too.
  @kinds ~w(climate climate_off climate_end climate_unknown)
  @boundaries ~w(connected disconnected)
  @context ~w(InsideTemp HvacLeftTemperatureRequest HvacRightTemperatureRequest HvacPower DefrostForPreconditioning)
  @max_gap_us 600_000_000

  def kinds, do: @kinds

  # Called while the per-car reading is locked by the ingestion transaction.
  def record(id, "PreconditioningEnabled", value, at, received) do
    kind =
      case value do
        true -> "climate"
        false -> "climate_off"
        _ -> "climate_unknown"
      end

    previous = Repo.one(from p in history(id), where: p.occurred_at < ^at)

    if previous && normalized(previous.kind) == kind && adjacent?(previous, at) do
      # Keep the first sample (and its cabin conditions) for the description,
      # but use the most recent observation to narrow the next transition.
      append(id, previous.at, previous.kind, %{"last_at" => DateTime.to_iso8601(at)})
    else
      evidence = if value == true, do: context(id, at), else: %{}
      detail = Map.put(evidence, "received_at", DateTime.to_iso8601(received))
      event = %{car_id: id, kind: kind, occurred_at: at, source: "telemetry", detail: detail}
      Repo.insert_all("fleet_events", [event], prefix: "private", on_conflict: :nothing)
    end
  end

  # MQTT delivers the fields of one sample separately, in no particular order.
  def record(id, field, value, at, _) when field in @context and not is_nil(value) do
    append(id, at, "climate", %{field => value})
  end

  def record(_, _, _, _, _), do: :ok

  # A buffered packet can arrive after the first off. Only refine the open
  # interval between an existing on/off pair. Never replay a state into the
  # live reading, move a boundary backwards, or bridge an invalid observation.
  def refine(id, value, at, received) do
    samples = history(id, @kinds)
    before = from p in samples, where: p.occurred_at <= ^at

    following =
      from p in exclude(samples, :order_by),
        where: p.occurred_at > ^at,
        order_by: [asc: p.occurred_at, desc: p.kind]

    with %{kind: "climate"} = on <- Repo.one(before),
         true <- DateTime.after?(at, last_sample(on)),
         %{kind: off} when off in ["climate_off", "climate_end"] <- Repo.one(following) do
      record(id, "PreconditioningEnabled", value, at, received)
    end
  end

  defp context(id, at) do
    Repo.all(
      from r in "fleet_readings",
        where: r.car_id == ^id and r.measured_at == ^at and r.field in @context,
        select: {r.field, r.data}
    )
    |> Map.new(fn {key, data} -> {key, data["value"]} end)
  end

  defp append(id, at, kind, values) do
    Repo.update_all(
      from(e in "fleet_events",
        prefix: "private",
        where:
          e.car_id == ^id and e.occurred_at == ^at and e.kind == ^kind and e.source == "telemetry",
        update: [
          set: [detail: fragment("COALESCE(?, '{}'::jsonb) || ?::jsonb", e.detail, ^values)]
        ]
      ),
      []
    )
  end

  defp history(id, kinds \\ @kinds ++ @boundaries) do
    from e in "fleet_events",
      prefix: "private",
      where: e.car_id == ^id and e.source == "telemetry" and e.kind in ^kinds,
      order_by: [desc: e.occurred_at, desc: e.kind],
      limit: 1,
      select: %{
        at: type(e.occurred_at, :utc_datetime_usec),
        kind: e.kind,
        detail: type(e.detail, :map)
      }
  end

  # Look outside the page and time range. Keep the nearest state (including
  # unknown/off) separate from the latest connection change between samples.
  # This also accounts for connectivity packets delivered out of order.
  def with_previous(page, id) do
    prior =
      from p in history(id, @kinds),
        where: parent_as(:event).source == "telemetry" and parent_as(:event).kind in @kinds,
        where: p.occurred_at < parent_as(:event).at

    connection =
      from b in history(id, @boundaries),
        where: b.occurred_at >= parent_as(:prior).at and b.occurred_at <= parent_as(:event).at

    # A reconnect can deliver a buffered off sample. Connectivity timestamps
    # use whole seconds and can be later than the car's measurement. Look for
    # the first reconnect after that sample only for an unresolved disconnect.
    delivery =
      from r in "fleet_events",
        prefix: "private",
        where:
          parent_as(:connection).kind == "disconnected" and parent_as(:prior).kind == "climate",
        where: parent_as(:event).kind in ["climate_off", "climate_end"],
        where: r.car_id == ^id and r.source == "telemetry" and r.kind == "connected",
        where: r.occurred_at > parent_as(:event).at,
        order_by: [asc: r.occurred_at],
        limit: 1,
        select: %{at: type(r.occurred_at, :utc_datetime_usec)}

    from e in subquery(page),
      as: :event,
      left_lateral_join: p in subquery(prior),
      as: :prior,
      on: true,
      left_lateral_join: b in subquery(connection),
      as: :connection,
      on: true,
      left_lateral_join: r in subquery(delivery),
      on: true,
      order_by: [desc: e.at, asc: e.kind, asc: e.source],
      select: {e, p, %{at: b.at, kind: b.kind, connected_at: r.at}}
  end

  def describe(%{source: "telemetry", kind: kind} = event, previous, connection)
      when kind in @kinds do
    previous = if previous[:at], do: previous
    current = normalized(kind)
    prior = if previous, do: normalized(previous.kind)
    last = if previous, do: last_sample(previous)
    received = timestamp(event.detail, "received_at")

    boundary = boundary_after(connection, last)

    transition =
      case {prior, current, boundary} do
        {"climate", "climate_off", "connected"} ->
          :reconnect

        {"climate", "climate_off", "disconnected"} ->
          if delivered_on_reconnect?(connection.connected_at, received) and
               DateTime.after?(event.at, last),
             do: :reconnect

        {"climate", "climate_off", nil} ->
          if adjacent?(previous, event.at), do: :direct

        {"climate_off", "climate", nil} ->
          if adjacent?(previous, event.at), do: :direct

        _ ->
          nil
      end

    changed? = not is_nil(transition)

    {kind, name, data} =
      case {current, changed?} do
        {"climate", true} -> {"climate", "预调温开启", event.detail}
        {"climate", false} -> {"climate", "预调温处于开启状态", event.detail}
        {"climate_off", true} -> {"climate_end", "预调温结束", previous.detail}
        {"climate_off", false} -> {"climate_off", "预调温处于关闭状态", nil}
        {"climate_unknown", _} -> {"climate_unknown", "预调温信号不可用", nil}
      end

    {mode, evidence} =
      if kind in ["climate", "climate_end"], do: direction(data || %{}), else: {nil, nil}

    note =
      cond do
        !changed? ->
          uncertainty(current, previous, boundary, event.at)

        transition == :reconnect and !adjacent?(previous, event.at) ->
          "两次采样相隔超过 10 分钟，期间可能多次开启或关闭。"

        true ->
          nil
      end

    Map.merge(event, %{
      kind: kind,
      label: name,
      mode: mode,
      evidence: evidence,
      observed_at: if(kind == "climate_end", do: previous.at, else: event.at),
      after_at: if(changed?, do: last),
      previous_off_at: if(prior == "climate_off" and current == "climate_off", do: last),
      reconnected?: transition == :reconnect,
      received_at: received,
      note: note
    })
  end

  def describe(event, _, _), do: event

  # Receipt identifies the delivery session, never the bounds of the change.
  defp delivered_on_reconnect?(%DateTime{} = connected, %DateTime{} = received),
    do:
      not DateTime.after?(connected, received) and
        DateTime.to_unix(connected) == DateTime.to_unix(received)

  defp delivered_on_reconnect?(_, _), do: false

  # A delayed connection event may land inside a group of equal samples.
  # Trust the most recent reading. Treat a simultaneous disconnect as a gap.
  defp boundary_after(%{at: %DateTime{} = at, kind: kind}, %DateTime{} = last) do
    case DateTime.compare(at, last) do
      :gt -> kind
      :eq when kind == "disconnected" -> kind
      _ -> nil
    end
  end

  defp boundary_after(_, _), do: nil

  defp normalized("climate_end"), do: "climate_off"
  defp normalized(kind), do: kind

  defp last_sample(sample) do
    last = timestamp(sample.detail, "last_at")
    if last && DateTime.after?(last, sample.at), do: last, else: sample.at
  end

  defp adjacent?(previous, at),
    do: DateTime.diff(at, last_sample(previous), :microsecond) in 1..@max_gap_us

  defp timestamp(data, key) do
    with value when is_binary(value) <- data[key],
         {:ok, at, _} <- DateTime.from_iso8601(value) do
      at
    else
      _ -> nil
    end
  end

  defp uncertainty("climate_unknown", _, _, _), do: "车辆未提供有效开关值，暂停判断状态变化。"

  defp uncertainty("climate_off", %{kind: kind}, _, _)
       when kind in ["climate_off", "climate_end"],
       do: "两次采样均为关闭，期间未记录到开启。"

  defp uncertainty(kind, previous, boundary, at) do
    reason =
      cond do
        is_nil(previous) -> "首次收到状态"
        previous.kind == "climate_unknown" -> "上次信号无效"
        boundary == "disconnected" -> "遥测连接断开，尚无重连记录"
        normalized(previous.kind) == kind -> "前后两次采样状态相同"
        boundary == "connected" -> "遥测重连后首次看到开启状态"
        !DateTime.after?(at, last_sample(previous)) -> "采样时间顺序异常"
        !adjacent?(previous, at) -> "两次采样相隔超过 10 分钟"
        true -> "未观察到状态变化"
      end

    change = if kind == "climate", do: "开启", else: "结束"
    "#{reason}，无法确定#{change}时间。"
  end

  defp direction(%{"DefrostForPreconditioning" => true}), do: {"出发前除霜", "车辆报告出发前除霜已开启"}

  defp direction(%{"HvacPower" => mode})
       when mode not in ["HvacPowerStatePrecondition", "HvacPowerStateOn", nil],
       do: {"方向未知", "空调状态不能确认制热或制冷"}

  defp direction(%{
         "InsideTemp" => inside,
         "HvacLeftTemperatureRequest" => left,
         "HvacRightTemperatureRequest" => right
       })
       when is_number(inside) and is_number(left) and is_number(right) and
              inside >= -60 and inside <= 100 and left >= 15 and left <= 30 and right >= 15 and
              right <= 30 do
    mode =
      cond do
        min(left, right) - inside >= 1 -> "推测预热"
        inside - max(left, right) >= 1 -> "推测预冷"
        true -> "方向未知"
      end

    {mode, "车内 #{inside}°C，左右设定 #{left}°C / #{right}°C"}
  end

  defp direction(_), do: {"方向未知", "缺少同一时刻的车内温度或左右设定温度"}
end
