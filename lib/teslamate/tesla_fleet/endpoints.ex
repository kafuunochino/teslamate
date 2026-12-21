defmodule TeslaMate.TeslaFleet.Endpoints do
  @moduledoc false
  alias TeslaMate.TeslaFleet
  alias TeslaMate.TeslaFleet.{Client, Config, Scopes}

  @details ~w(charge_state climate_state drive_state gui_settings vehicle_config vehicle_state)
  @schedules ~w(charge_schedule_data preconditioning_schedule_data)
  @vehicle_read ~w(drivers mobile_enabled nearby_charging_sites recent_alerts data_report service_data service_history
    vehicle_data_cached release_notes fleet_telemetry_config fleet_telemetry_errors specs)
  @dx %{
    "warranty_details" => "warranty/details",
    "options" => "vehicles/options",
    "eligible_upgrades" => "vehicles/upgrades/eligibility",
    "eligible_subscriptions" => "vehicles/subscriptions/eligibility"
  }
  @sites ~w(live_status site_info site_status backup_time_remaining charger_live_status tariff_rate)
  @storage ~w(backup off_grid_vehicle_charging_reserve operation storm_mode grid_import_export time_of_use_settings)

  def call(user, session, grant, car, op, args) do
    vin = car && car.vin
    private? = car != nil and Scopes.location?(Scopes.effective(grant), grant.vehicles[vin])

    with :ok <- location(op, args, private?),
         :ok <- site(op, args, grant.access),
         :ok <- online(op, vin, grant.access, args),
         :ok <- pairing(op, vin, grant, user, session),
         :ok <- TeslaFleet.current_grant(user, session, grant, vin),
         {:ok, response} <- execute(op, vin, args, grant.access),
         {:ok, data} <- normalize(op, vin, response),
         :ok <- check_response(user, session, grant, vin, op) do
      {:ok, redact(data, op.id, private?, 0)}
    else
      {:error, {:http, 404}} when op.id == "vehicle_data_cached" -> {:error, :no_cache}
      {:error, {:http, 412}} when op.id == "vehicle_data_cached" -> {:error, :cache_unsupported}
      {:error, reason} -> {:error, reason}
      _ -> {:error, :invalid_response}
    end
  end

  defp check_response(user, session, grant, vin, op) do
    case TeslaFleet.current_grant(user, session, grant, vin) do
      :ok -> :ok
      _ when op.kind != :read -> {:error, :unknown_result}
      _ -> {:error, :invalid_state}
    end
  end

  defp location(%{location: true}, _, false), do: {:error, :location_denied}

  defp location(%{id: "vehicle_data"}, %{"sections" => s}, false) when s in ["location", "all"],
    do: {:error, :location_denied}

  defp location(_, _, _), do: :ok

  defp site(%{target: :site}, %{"energy_site_id" => id}, access) do
    with {:ok, %{"response" => products}} when is_list(products) <-
           Client.request(:get, "/api/1/products", access),
         true <-
           Enum.any?(products, fn
             %{"energy_site_id" => sid} when is_integer(sid) or is_binary(sid) ->
               to_string(sid) == to_string(id)

             _ ->
               false
           end) do
      :ok
    else
      {:error, _} = e -> e
      _ -> {:error, :site_denied}
    end
  end

  defp site(_, _, _), do: :ok

  defp online(%{online: true} = op, vin, access, args) do
    with {:ok, %{"response" => %{"vin" => ^vin} = v}} <-
           Client.request(:get, "/api/1/vehicles/" <> vin, access) do
      cond do
        v["state"] != "online" ->
          {:error, :asleep}

        v["in_service"] == true and op.kind == :command ->
          {:error, :in_service}

        true ->
          location(op, args, not match?(%{"granular_access" => %{"hide_private" => true}}, v))
      end
    else
      {:error, _} = e -> e
      _ -> {:error, :unknown_vehicle}
    end
  end

  defp online(_, _, _, _), do: :ok

  defp pairing(%{kind: :command, route: route}, vin, grant, user, session)
       when route in [:proxy, :legacy] do
    with :ok <- TeslaFleet.current_grant(user, session, grant, vin),
         {:ok, %{"response" => status}} when is_map(status) <- fleet_status(vin, grant.access) do
      required = get_in(status, ["vehicle_info", vin, "vehicle_command_protocol_required"])

      paired =
        vin in List.wrap(status["key_paired_vins"]) and
          vin not in List.wrap(status["unpaired_vins"])

      cond do
        route == :legacy and required != false -> {:error, :signed_unsupported}
        required == false or paired -> :ok
        true -> {:error, :key_missing}
      end
    else
      {:error, _} = e -> e
      _ -> {:error, :key_missing}
    end
  end

  defp pairing(_, _, _, _, _), do: :ok

  defp execute(%{partner: true, scopes: [scope]} = op, vin, args, _) do
    Client.partner(scope, fn token -> request(op, vin, args, token) end)
  end

  defp execute(op, vin, args, access), do: request(op, vin, args, access)

  defp request(%{kind: :command, route: :proxy, id: id}, vin, args, token),
    do: Client.command(vin, id, token, args)

  defp request(%{kind: :command, id: id}, vin, args, token),
    do: Client.request(:post, "/api/1/vehicles/#{vin}/command/#{id}", token, args)

  defp request(%{id: "fleet_status"}, vin, _, token), do: fleet_status(vin, token)

  defp request(%{target: :site, id: id}, _, %{"energy_site_id" => sid} = args, token) do
    p = Map.delete(args, "energy_site_id")
    base = "/api/1/energy_sites/#{sid}/"

    case id do
      k when k in @sites -> get(base <> k, %{}, token)
      k when k in @storage -> Client.request(:post, base <> k, token, p)
      "charge_history" -> get(base <> "telemetry_history", Map.put(p, "kind", "charge"), token)
      "backup_history" -> get(base <> "calendar_history", Map.put(p, "kind", "backup"), token)
      "energy_history" -> get(base <> "calendar_history", Map.put(p, "kind", "energy"), token)
    end
  end

  defp request(%{id: id}, vin, p, token) do
    base = "/api/1/vehicles/#{vin}"

    case id do
      "vehicle" ->
        get(base, %{}, token)

      k when k in @vehicle_read ->
        get(base <> "/" <> k, p, token)

      k when is_map_key(@dx, k) ->
        get("/api/1/dx/" <> @dx[k], %{"vin" => vin}, token)

      "vehicle_data" ->
        sections =
          case p["sections"] do
            "schedule" -> @schedules
            "location" -> ~w(drive_state location_data)
            "normal" -> @details
            "all" -> @details ++ @schedules ++ ["location_data"]
          end

        get(base <> "/vehicle_data", %{"endpoints" => Enum.join(sections, ";")}, token)

      "wake_up" ->
        Client.request(:post, base <> "/wake_up", token, %{})

      "drivers_remove" ->
        Client.request(:delete, base <> "/drivers?" <> URI.encode_query(p), token)

      "request_data_report" ->
        Client.request(:post, base <> "/data_report", token, p)

      "service_visit" ->
        get(base <> "/service_history/" <> p["service_visit_id"], %{}, token)

      "share_invites" ->
        get(base <> "/invitations", p, token)

      "share_invites_create" ->
        Client.request(:post, base <> "/invitations", token, %{})

      "share_invites_revoke" ->
        Client.request(:post, base <> "/invitations/" <> p["id"] <> "/revoke", token, %{})

      "share_invites_redeem" ->
        Client.request(:post, "/api/1/invitations/redeem", token, p)

      "fleet_telemetry_delete" ->
        Client.request(:delete, base <> "/fleet_telemetry_config", token)

      "list" ->
        get("/api/1/vehicles", p, token)

      k when k in ~w(me orders region) ->
        get("/api/1/users/" <> k, p, token)

      "products" ->
        get("/api/1/products", p, token)

      "charging_history" ->
        dates =
          if p["start_date"],
            do: %{
              "startTime" => p["start_date"] <> "T00:00:00+08:00",
              "endTime" => p["end_date"] <> "T23:59:59+08:00"
            },
            else: %{}

        query = Map.take(p, ["pageNo", "pageSize"]) |> Map.merge(dates) |> Map.put("vin", vin)
        get("/api/1/dx/charging/history", query, token)

      "charging_sessions" ->
        get(
          "/api/1/dx/charging/sessions",
          %{
            "vin" => vin,
            "limit" => p["limit"],
            "offset" => p["offset"],
            "date_from" => p["start_date"],
            "date_to" => p["end_date"]
          },
          token
        )

      "enterprise_roles" ->
        get("/api/1/dx/enterprise/v1/#{vin}/roles", p, token)

      "enterprise_payer" ->
        Client.request(:post, "/api/1/dx/enterprise/v1/#{vin}/payer", token, p)

      "pricing" ->
        Client.request(:post, "/api/1/dx/vehicles/pricing", token, p)

      "partner_errors" ->
        get("/api/1/partner_accounts/fleet_telemetry_errors", p, token)

      "partner_error_vins" ->
        get("/api/1/partner_accounts/fleet_telemetry_error_vins", p, token)

      k when k in ~w(partner_register partner_public_key) ->
        with {:ok, c} <- Config.get() do
          domain = c["domain"] || URI.parse(c["origin"]).host

          if k == "partner_register",
            do: Client.request(:post, "/api/1/partner_accounts", token, %{"domain" => domain}),
            else: get("/api/1/partner_accounts/public_key", %{"domain" => domain}, token)
        end
    end
  end

  defp get(path, query, token) when map_size(query) == 0, do: Client.request(:get, path, token)

  defp get(path, query, token),
    do: Client.request(:get, path <> "?" <> URI.encode_query(query), token)

  defp fleet_status(vin, access),
    do: Client.request(:post, "/api/1/vehicles/fleet_status", access, %{"vins" => [vin]})

  defp normalize(_, _, %{"error" => err}) when err not in [nil, "", false],
    do: {:error, :vehicle_rejected}

  defp normalize(_, _, %{"response" => %{"result" => false}}), do: {:error, :vehicle_rejected}

  defp normalize(%{kind: :command}, _, %{"response" => %{"result" => true} = response}),
    do: {:ok, Map.take(response, ["result", "queued"])}

  defp normalize(%{kind: :command}, _, _), do: {:error, :unknown_result}

  defp normalize(%{id: "wake_up"}, vin, %{"response" => %{"vin" => vin, "state" => state}}),
    do: {:ok, %{"state" => state}}

  defp normalize(%{id: "wake_up"}, _, _), do: {:error, :unknown_result}

  defp normalize(%{id: id}, vin, %{"response" => %{"data" => rows} = data})
       when id in ["charging_history", "charging_sessions"] and is_list(rows) do
    {:ok, Map.put(data, "data", Enum.filter(rows, &match?(%{"vin" => ^vin}, &1)))}
  end

  defp normalize(%{id: id}, _, _) when id in ["charging_history", "charging_sessions"],
    do: {:error, :invalid_response}

  defp normalize(%{target: :vehicle}, vin, %{"response" => %{"vin" => returned}})
       when vin != returned, do: {:error, :unknown_vehicle}

  defp normalize(%{kind: :write}, _, %{"response" => %{"code" => code}})
       when is_integer(code) and code >= 400, do: {:error, :vehicle_rejected}

  defp normalize(_, _, %{"response" => nil}), do: {:error, :invalid_response}

  defp normalize(_, _, %{"response" => response, "pagination" => page}),
    do: {:ok, %{"data" => response, "pagination" => page}}

  defp normalize(_, _, %{"response" => response}), do: {:ok, response}
  defp normalize(_, _, %{} = body), do: {:ok, body}

  # Never copy OAuth credentials, key material, signed URLs or driver PINs
  # into socket state, crash diagnostics, cookies or the rendered page.
  @hidden ~r/(token|secret|password|authorization|private_?key|public_?key|pubkey|signature|verification|vault_?uuid|challenge|key_?hash|pin_?code|security_?key|session_?key|private_?data|access_?key|_url$|^(ca|pin|passcode|code|key|access|refresh|authorization|cookie|credentials?|url)$)/i
  @location ~r/(latitude|longitude|location|destination|route_?line|gps|address|position|coordinates?|(^|_)(lat|lon|lng)($|_))/i
  defp redact(_, _, _, depth) when depth > 12, do: nil

  defp redact(data, id, location, depth) when is_map(data) do
    for {key, value} <- data,
        is_binary(key),
        byte_size(key) < 180,
        not Regex.match?(@hidden, key),
        id == "share_invites_create" or key != "share_link",
        location or not Regex.match?(@location, key),
        into: %{},
        do: {key, redact(value, id, location, depth + 1)}
  end

  defp redact(data, id, location, depth) when is_list(data),
    do: Enum.map(Enum.take(data, 500), &redact(&1, id, location, depth + 1))

  defp redact(value, _, _, _) when is_binary(value), do: String.slice(value, 0, 4096)
  defp redact(value, _, _, _) when is_number(value) or is_boolean(value), do: value
  defp redact(_, _, _, _), do: nil
end
