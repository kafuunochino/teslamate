defmodule TeslaMate.TeslaFleet.Preconditioning do
  @moduledoc """
  PreconditioningEnabled is a state sample. Only two opposite, uninterrupted
  observations bound a change. Firmware does not report the initiator or mode.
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

  # Called in the reading transaction after its per-car/field upsert has
  # rejected duplicates and out-of-order readings.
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

  defp history(id) do
    from e in "fleet_events",
      prefix: "private",
      where: e.car_id == ^id and e.source == "telemetry" and e.kind in ^(@kinds ++ @boundaries),
      order_by: [desc: e.occurred_at, desc: e.kind],
      limit: 1,
      select: %{
        at: type(e.occurred_at, :utc_datetime_usec),
        kind: e.kind,
        detail: type(e.detail, :map)
      }
  end

  # Look outside the page and time range for the preceding sample. This also
  # respects connectivity events delivered after the temperature readings.
  def with_previous(page, id) do
    prior =
      from p in history(id),
        where: parent_as(:event).source == "telemetry" and parent_as(:event).kind in @kinds,
        where:
          p.occurred_at < parent_as(:event).at or
            (p.occurred_at == parent_as(:event).at and p.kind in @boundaries)

    from e in subquery(page),
      as: :event,
      left_lateral_join: p in subquery(prior),
      on: true,
      order_by: [desc: e.at, asc: e.kind, asc: e.source],
      select: {e, p}
  end

  def describe(%{source: "telemetry", kind: kind} = event, previous) when kind in @kinds do
    previous = if previous[:at], do: previous
    current = normalized(kind)
    prior = if previous, do: normalized(previous.kind)

    changed? =
      {prior, current} in [{"climate", "climate_off"}, {"climate_off", "climate"}] and
        adjacent?(previous, event.at)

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

    Map.merge(event, %{
      kind: kind,
      label: name,
      mode: mode,
      evidence: evidence,
      observed_at: if(kind == "climate_end", do: previous.at, else: event.at),
      after_at: if(changed?, do: last_sample(previous)),
      received_at: timestamp(event.detail, "received_at"),
      note: if(!changed?, do: uncertainty(current, previous, event.at))
    })
  end

  def describe(event, _), do: event

  defp normalized("climate_end"), do: "climate_off"
  defp normalized(kind), do: kind
  defp last_sample(sample), do: timestamp(sample.detail, "last_at") || sample.at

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

  defp uncertainty("climate_unknown", _, _), do: "车辆未提供有效开关值，暂停判断状态变化。"

  defp uncertainty(kind, previous, at) do
    reason =
      cond do
        is_nil(previous) -> "首次收到状态"
        previous.kind in @boundaries -> "遥测连接发生变化"
        previous.kind == "climate_unknown" -> "上次信号无效"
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
