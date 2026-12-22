defmodule TeslaMate.TeslaFleet.MotionSubscription do
  @moduledoc """
  One-shot upgrade of an existing subscription on explicit enablement.
  A pending request belongs to the binding, not the VIN. It can survive
  OAuth renewal but not unbinding. Never retarget another receiver or add GPS.
  """
  import Ecto.Query
  alias TeslaMate.Repo
  alias TeslaMate.Accounts.UserCar
  alias TeslaMate.TeslaFleet.{Activity, Client, CloudStatus, Config, Scopes, Signals}
  alias TeslaMate.Vehicles.ActivityWindow

  def request(id) do
    if ActivityWindow.smart?() do
      {n, _} =
        Repo.update_all(
          from(b in UserCar, where: b.car_id == ^id and is_nil(b.motion_requested_at)),
          set: [motion_requested_at: DateTime.utc_now()]
        )

      if n > 0, do: Activity.record(id, "motion_pending", "local")
    end

    :ok
  end

  def cancel(id) do
    Repo.update_all(from(b in UserCar, where: b.car_id == ^id), set: [motion_requested_at: nil])
    :ok
  end

  def sync(user, grant, car_id, vin, requested_at) do
    pending =
      from b in UserCar,
        where:
          b.car_id == ^car_id and b.user_id == ^user.id and
            b.motion_requested_at == ^requested_at

    allowed = fn ->
      ActivityWindow.smart?() and "vehicle_device_data" in Scopes.effective(grant) and
        CloudStatus.current?(user, grant, car_id, vin) and Repo.exists?(pending)
    end

    result =
      with true <- allowed.(),
           {:ok, local} <- Config.get(),
           {:ok, %{"response" => %{"config" => config} = response}} <-
             Client.request(
               :get,
               "/api/1/vehicles/" <> vin <> "/fleet_telemetry_config",
               grant.access
             ),
           true <- response["key_paired"] != false and allowed.(),
           {:ok, target} <- merge(config, local) do
        if target == config do
          :ready
        else
          case Client.configure(vin, grant.access, target) do
            {:ok, %{"response" => %{"updated_vehicles" => 1}}} -> :sent
            {:ok, %{"updated_vehicles" => 1}} -> :sent
            {:ok, _} -> :check
            error -> error
          end
        end
      else
        {:error, _} = error -> error
        _ -> :check
      end

    case result do
      {:error, reason} when reason in [:rate_limited, :network_error, :authorization_expired] ->
        result

      {:error, {:http, n}} when n in 500..599 ->
        result

      _ ->
        if allowed.() do
          {n, _} = Repo.update_all(pending, set: [motion_requested_at: nil])

          kind =
            case result do
              :ready -> "motion_ready"
              :sent -> "motion_sent"
              _ -> "motion_check"
            end

          if n > 0, do: Activity.record(car_id, kind, "local")
        end

        result
    end
  end

  def merge(
        %{"hostname" => host, "port" => port, "fields" => fields} = config,
        %{"telemetry_host" => host, "telemetry_port" => port, "telemetry_ca" => ca}
      )
      when is_binary(host) and byte_size(host) > 0 and is_integer(port) and port in 1..65535 and
             is_binary(ca) and is_map(fields) and map_size(fields) > 0 do
    if String.contains?(ca, "BEGIN CERTIFICATE") and
         Enum.all?(fields, fn {_, entry} -> is_map(entry) end) and
         (config["ca"] in [nil, ""] or
            (is_binary(config["ca"]) and String.trim(config["ca"]) == String.trim(ca))) do
      target = Signals.motion_fields(fields)

      if target == fields,
        do: {:ok, config},
        else: {:ok, config |> Map.put("fields", target) |> Map.put("ca", ca)}
    else
      {:error, :receiver_mismatch}
    end
  end

  def merge(_, _), do: {:error, :receiver_mismatch}
end
