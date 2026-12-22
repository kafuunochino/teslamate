defmodule TeslaMate.TeslaFleet.Readings do
  @moduledoc "Timestamped Fleet Telemetry readings. Unknown VINs and fields are never imported."
  import Ecto.Query
  alias TeslaMate.{Repo, TeslaFleet}
  alias TeslaMate.TeslaFleet.Signals

  @fields %{
    "PackVoltage" => {:pack_voltage, :number, 0, 1500},
    "PackCurrent" => {:pack_current, :number, -3000, 3000},
    "ModuleTempMax" => {:module_temp_max, :number, -100, 250},
    "ModuleTempMin" => {:module_temp_min, :number, -100, 250},
    "InsideTemp" => {:inside_temp, :number, -100, 250},
    "OutsideTemp" => {:outside_temp, :number, -100, 250},
    "HvacLeftTemperatureRequest" => {:hvac_left_temp_setting, :number, -100, 250},
    "HvacRightTemperatureRequest" => {:hvac_right_temp_setting, :number, -100, 250},
    "DiStatorTempF" => {:front_motor_temp, :number, -100, 500},
    "DiStatorTempR" => {:rear_motor_temp, :number, -100, 500},
    "DiStatorTempREL" => {:rear_left_motor_temp, :number, -100, 500},
    "DiStatorTempRER" => {:rear_right_motor_temp, :number, -100, 500},
    "DiInverterTF" => {:front_inverter_temp, :number, -100, 250},
    "DiInverterTR" => {:rear_inverter_temp, :number, -100, 250},
    "DiInverterTREL" => {:rear_left_inverter_temp, :number, -100, 250},
    "DiInverterTRER" => {:rear_right_inverter_temp, :number, -100, 250},
    "DiHeatsinkTF" => {:front_heatsink_temp, :number, -100, 300},
    "DiHeatsinkTR" => {:rear_heatsink_temp, :number, -100, 300},
    "DiHeatsinkTREL" => {:rear_left_heatsink_temp, :number, -100, 300},
    "DiHeatsinkTRER" => {:rear_right_heatsink_temp, :number, -100, 300},
    "BrickVoltageMax" => {:brick_voltage_max, :number, 0, 10},
    "BrickVoltageMin" => {:brick_voltage_min, :number, 0, 10},
    "NumBrickVoltageMax" => {:num_brick_voltage_max, :integer, 1, 2000},
    "NumBrickVoltageMin" => {:num_brick_voltage_min, :integer, 1, 2000},
    "NumModuleTempMax" => {:num_module_temp_max, :integer, 0, 2000},
    "NumModuleTempMin" => {:num_module_temp_min, :integer, 0, 2000},
    "EnergyRemaining" => {:energy_remaining, :number, 0, 2000},
    "LifetimeEnergyUsed" => {:lifetime_energy_used, :number, 0, 10_000_000},
    "BMSState" => {:bms_state, :enum, nil, nil},
    "Hvil" => {:hvil, :enum, nil, nil},
    "BatteryLevel" => {:battery_level, :number, 0, 100},
    "Soc" => {:usable_battery_level, :number, 0, 100},
    "BatteryHeaterOn" => {:battery_heater_on, :boolean, nil, nil},
    "NotEnoughPowerToHeat" => {:not_enough_power_to_heat, :boolean, nil, nil},
    "PreconditioningEnabled" => {:is_preconditioning, :boolean, nil, nil},
    "ChargeLimitSoc" => {:charge_limit_soc, :number, 0, 100},
    "ChargerVoltage" => {:charger_voltage, :number, 0, 1500},
    "ACChargingPower" => {:ac_charging_power, :number, 0, 1000},
    "DCChargingPower" => {:dc_charging_power, :number, 0, 2000},
    "ACChargingEnergyIn" => {:ac_charging_energy_in, :number, 0, 2000},
    "DCChargingEnergyIn" => {:dc_charging_energy_in, :number, 0, 2000},
    "NominalFullPackEnergyKwh" => {:nominal_full_pack_energy, :number, 0, 2000},
    "BrickSocMinPercent" => {:brick_soc_min, :number, 0, 100},
    "LifetimeEnergyChargedKwh" => {:lifetime_charged_energy, :number, 0, 10_000_000}
  }
  @new_fields ~w(NominalFullPackEnergyKwh BrickSocMinPercent LifetimeEnergyChargedKwh)
  @enums %{
    "BMSState" =>
      ~w(BMSStateStandby BMSStateDrive BMSStateSupport BMSStateCharge BMSStateFEIM BMSStateClearFault BMSStateFault BMSStateWeld BMSStateTest),
    "Hvil" => ~w(HvilStatusFault HvilStatusOK)
  }

  def field_config(interval, include_new \\ false) do
    @fields
    |> Map.keys()
    |> Enum.reject(&(!include_new and &1 in @new_fields))
    |> Map.new(
      &{&1,
       %{
         "interval_seconds" =>
           if(&1 in ~w(PackVoltage PackCurrent), do: interval, else: max(interval, 10))
       }}
    )
  end

  def field_config_for_vehicle(interval, info) when is_map(info) do
    firmware = version_parts(info["firmware_version"])
    fields = field_config(interval, firmware >= {2026, 32, 0})

    if firmware >= {2026, 26, 6} and
         version_parts(info["fleet_telemetry_version"]) >= {1, 3, 0} do
      # New clients can send unchanged companion signals in the same payload.
      # BMS transitions capture session boundaries; energy/SOC and charging
      # pairs retain the shared timestamp needed by derived calculations.
      fields
      |> TeslaMate.TeslaFleet.Cells.companions()
      |> Map.update!(
        "PreconditioningEnabled",
        &Map.put(
          &1,
          "include_fields",
          ~w(InsideTemp HvacLeftTemperatureRequest HvacRightTemperatureRequest)
        )
      )
      |> Map.update!("BMSState", &Map.put(&1, "include_fields", ["EnergyRemaining", "Soc"]))
      |> Map.update!("EnergyRemaining", &Map.put(&1, "include_fields", ["Soc"]))
      |> Map.update!("ACChargingEnergyIn", &Map.put(&1, "include_fields", ["DCChargingEnergyIn"]))
    else
      fields
    end
  end

  def field_config_for_vehicle(interval, _), do: field_config(interval)

  defp version_parts(version) when is_binary(version) do
    case Regex.run(~r/^(\d+)\.(\d+)(?:\.(\d+))?/, version) do
      [_, major, minor, patch] ->
        {String.to_integer(major), String.to_integer(minor), String.to_integer(patch)}

      [_, major, minor] ->
        {String.to_integer(major), String.to_integer(minor), 0}

      _ ->
        {0, 0, 0}
    end
  end

  defp version_parts(_), do: {0, 0, 0}

  def decode(field, %{"value" => raw, "created_at" => time}, now \\ DateTime.utc_now()) do
    with true <- Signals.known?(field),
         {:ok, date, _} <- DateTime.from_iso8601(time),
         true <- DateTime.diff(date, now) <= 60 and date.year >= 2020 do
      case @fields[field] do
        {key, type, min, max} -> {:ok, key, normalize(raw, type, min, max, field), date}
        nil -> {:ok, field, Signals.normalize(field, raw), date}
      end
    else
      _ -> {:error, :invalid_reading}
    end
  rescue
    _ -> {:error, :invalid_reading}
  end

  def ingest(vin, field, payload) when is_binary(payload) and byte_size(payload) <= 4096 do
    with {:ok, %{"value" => _, "created_at" => _} = data} <- Jason.decode(payload),
         {:ok, _key, value, date} <- decode(field, data),
         :ok <- TeslaFleet.known_vehicle(vin),
         true <- Signals.accept?(field, vin),
         car_id when is_integer(car_id) <-
           Repo.one(from c in TeslaMate.Log.Car, where: c.vin == ^vin, select: c.id) do
      data = %{"value" => value, "invalid" => is_nil(value)}

      {:ok, changed} =
        Repo.transaction(fn ->
          received = DateTime.utc_now()

          %{num_rows: changed} =
            Ecto.Adapters.SQL.query!(
              Repo,
              """
              INSERT INTO public.fleet_readings (car_id, field, data, measured_at, received_at)
              VALUES ($1, $2, $3::jsonb, $4, $5)
              ON CONFLICT (car_id, field) DO UPDATE
              SET data = EXCLUDED.data, measured_at = EXCLUDED.measured_at, received_at = EXCLUDED.received_at
              WHERE fleet_readings.measured_at < EXCLUDED.measured_at
              """,
              [car_id, field, data, date, received]
            )

          case {changed, field} do
            {1, _} ->
              TeslaFleet.Activity.signal(car_id, field, value, date, received)

            {0, "PreconditioningEnabled"} ->
              TeslaFleet.Preconditioning.refine(car_id, value, date, received)

            _ ->
              :ok
          end

          TeslaMate.TeslaFleet.SignalTrends.record(car_id, field, value, date)
          TeslaMate.TeslaFleet.Cells.record(car_id, field, value, date)
          TeslaMate.TeslaFleet.Energy.record(car_id, field, value, date)
          TeslaMate.TeslaFleet.Motion.record(car_id, field, value, date)
          changed
        end)

      if changed == 1 do
        alias TeslaMate.Vehicles.ActivityWindow
        ActivityWindow.notify(car_id, ActivityWindow.event(field, value), date)
        TeslaMate.TeslaFleet.Motion.notify(car_id, field)
      end

      if changed == 1 and field == "BMSState" and value in ["BMSStateDrive", "BMSStateCharge"] and
           DateTime.diff(DateTime.utc_now(), date) in -5..30 do
        Phoenix.PubSub.broadcast(TeslaMate.PubSub, "fleet:activity:#{car_id}", :fleet_activity)
      end

      :ok
    else
      _ -> :ignored
    end
  end

  def ingest(_, _, _), do: :ignored

  def merge_readings(existing, car_id, now \\ DateTime.utc_now()) do
    rows =
      Repo.all(
        from r in "fleet_readings",
          where: r.car_id == ^car_id,
          select: %{
            field: r.field,
            data: r.data,
            measured_at: type(r.measured_at, :utc_datetime_usec)
          }
      )

    Enum.reduce(rows, existing, fn row, acc ->
      case @fields[row.field] do
        {key, _, _, _} ->
          previous = acc[key]

          if is_nil(previous) or is_nil(previous.measured_at) or
               DateTime.compare(row.measured_at, previous.measured_at) != :lt do
            reading = %{
              value: row.data["value"],
              measured_at: row.measured_at,
              fresh?: not row.data["invalid"] and DateTime.diff(now, row.measured_at) in -5..60,
              source: :telemetry
            }

            Map.put(acc, key, reading)
          else
            acc
          end

        _ ->
          acc
      end
    end)
    |> difference(:unavailable_level, :battery_level, :usable_battery_level, 1)
    |> difference(:brick_voltage_delta_mv, :brick_voltage_max, :brick_voltage_min, 1000)
    |> difference(:module_temp_delta, :module_temp_max, :module_temp_min, 1)
    |> TeslaMate.BatteryData.derive_temperature_delta()
  end

  # A current drive/charge transition can confirm activity without contacting
  # the vehicle. Neither MQTT delivery time nor a replayed value is sufficient.
  def active?(car_id, now \\ DateTime.utc_now()) do
    case Repo.one(
           from r in "fleet_readings",
             where: r.car_id == ^car_id and r.field == "BMSState",
             select: {r.data, type(r.measured_at, :utc_datetime_usec)}
         ) do
      {%{"value" => state, "invalid" => false}, timestamp}
      when state in ["BMSStateDrive", "BMSStateCharge"] ->
        DateTime.diff(now, timestamp) in -5..30

      _ ->
        false
    end
  end

  @doc "Local reception summary for cars already authorized by the caller."
  def reception([]), do: %{}

  def reception(car_ids) do
    Repo.all(
      from r in "fleet_readings",
        where: r.car_id in ^car_ids,
        group_by: r.car_id,
        select:
          {r.car_id,
           %{
             fields: count(r.field),
             received_at: type(max(r.received_at), :utc_datetime_usec),
             measured_at: type(max(r.measured_at), :utc_datetime_usec)
           }}
    )
    |> Map.new()
  end

  def last_received(car_id) do
    Repo.one(
      from r in "fleet_readings",
        where: r.car_id == ^car_id,
        select: type(max(r.received_at), :utc_datetime_usec)
    )
  end

  defp difference(data, key, a, b, factor) do
    with %{value: av, measured_at: %DateTime{} = time, source: source} = left when is_number(av) <-
           data[a],
         %{value: bv, measured_at: ^time, source: ^source} = right when is_number(bv) <- data[b],
         true <- av >= bv do
      Map.put(data, key, %{left | value: (av - bv) * factor, fresh?: left.fresh? and right.fresh?})
    else
      _ -> Map.delete(data, key)
    end
  end

  defp normalize(value, :boolean, _, _, _) when is_boolean(value), do: value
  defp normalize("true", :boolean, _, _, _), do: true
  defp normalize("false", :boolean, _, _, _), do: false
  defp normalize(value, :enum, _, _, field), do: if(value in @enums[field], do: value)

  defp normalize(value, type, min, max, field)
       when is_binary(value) and type in [:number, :integer] do
    case Float.parse(value) do
      {number, ""} -> normalize(number, type, min, max, field)
      _ -> nil
    end
  end

  defp normalize(value, type, min, max, _)
       when is_number(value) and type in [:number, :integer] do
    if value >= min and value <= max and (type != :integer or trunc(value) == value), do: value
  end

  defp normalize(_, _, _, _, _), do: nil
end
