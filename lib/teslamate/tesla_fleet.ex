defmodule TeslaMate.TeslaFleet do
  @moduledoc "Official Tesla OAuth connection, isolated from the existing collector credentials."
  import Ecto.Query
  alias TeslaMate.{Accounts, Repo}
  alias TeslaMate.Accounts.{User, UserCar}
  alias TeslaMate.Log.Car
  alias TeslaMate.TeslaFleet.{Client, CloudStatus, Config, Connection, Readings, Scopes}

  # Compatibility for trusted maintenance callers; request handlers must pass a user.
  def connection, do: Repo.one(from c in Connection, order_by: c.id, limit: 1)

  def connection(%User{} = user) do
    if Accounts.active?(user), do: Repo.get_by(Connection, authorized_by_id: user.id)
  end

  def connection(_), do: nil

  def connected_cars(%User{} = user), do: connection_overview(user).cars

  def connection_overview(%User{} = user) do
    case connection(user) do
      nil ->
        %{connected: false, cars: [], scopes: [], reconnect_at: nil, expires_at: nil}

      c ->
        vins = Map.keys(c.vehicles)

        cars =
          Repo.all(
            from car in Car,
              join: binding in UserCar,
              on: binding.car_id == car.id,
              where:
                binding.user_id == ^user.id and car.vin in ^vins and
                  is_nil(car.account_archived_at),
              order_by: car.id
          )

        %{
          connected: true,
          cars: cars,
          scopes: Scopes.effective(c),
          reconnect_at: c.reconnect_at,
          expires_at: c.expires_at
        }
    end
  end

  def start_authorization(session_token),
    do: start_authorization(session_token, ["vehicle_location"])

  def start_authorization(session_token, options) when is_binary(session_token) do
    with {:ok, scopes} <- Scopes.requested(options),
         user when not is_nil(user) <- Accounts.get_user_by_session_token(session_token),
         true <- Accounts.active?(user),
         {:ok, c} <- Config.get() do
      state = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
      now = DateTime.utc_now()

      Repo.delete_all(
        from s in "fleet_oauth_states", prefix: "private", where: s.expires_at < ^now
      )

      Repo.insert_all(
        "fleet_oauth_states",
        [
          %{
            hash: hash(state),
            session_hash: hash(session_token),
            expires_at: DateTime.add(now, 600)
          }
        ],
        prefix: "private"
      )

      url =
        c["login"] <>
          "/oauth2/v3/authorize?" <>
          URI.encode_query(%{
            "client_id" => c["client_id"],
            "redirect_uri" => c["redirect_uri"],
            "response_type" => "code",
            "scope" => Enum.join(scopes, " "),
            "state" => state,
            "locale" => "zh-CN",
            "prompt_missing_scopes" => "true",
            "require_requested_scopes" => "true"
          })

      {:ok, url, state}
    else
      {:error, :invalid_scope} -> {:error, :invalid_scope}
      _ -> {:error, :not_configured}
    end
  end

  def consume_state(state, expected, session_token)
      when is_binary(state) and is_binary(expected) and is_binary(session_token) do
    with true <- byte_size(state) <= 256 and Plug.Crypto.secure_compare(state, expected),
         user when not is_nil(user) <- Accounts.get_user_by_session_token(session_token),
         true <- Accounts.active?(user) do
      now = DateTime.utc_now()

      {count, _} =
        Repo.delete_all(
          from s in "fleet_oauth_states",
            prefix: "private",
            where:
              s.hash == ^hash(state) and s.session_hash == ^hash(session_token) and
                s.expires_at > ^now
        )

      if count == 1, do: {:ok, user}, else: {:error, :invalid_state}
    else
      _ -> {:error, :invalid_state}
    end
  end

  def consume_state(_, _, _), do: {:error, :invalid_state}

  def connect(code, user, session_token \\ nil)

  def connect(code, user, session_token) when is_binary(code) and byte_size(code) <= 4096 do
    with true <- Accounts.active?(user),
         {:ok, tokens} <- Client.exchange(code),
         {:ok, attrs} <- token_attributes(tokens),
         {:ok, vehicles} <- list_vehicles(attrs.access, 1, []) do
      result =
        Repo.transaction(fn ->
          current = Repo.one(from u in User, where: u.id == ^user.id, lock: "FOR UPDATE")

          unless current && current.status == :active && current.auth_version == user.auth_version,
            do: Repo.rollback(:permission_denied)

          if session_token && Accounts.get_user_by_session_token(session_token) == nil,
            do: Repo.rollback(:invalid_state)

          # Serialize VIN insertion and ownership assignment across OAuth callbacks
          # and administrator grants. The unique ownership index is the final guard.
          Repo.query!("SELECT pg_advisory_xact_lock(847300003)")

          vehicles =
            Map.new(Enum.filter(vehicles, &valid_vehicle?/1), fn v ->
              {v["vin"],
               Map.take(
                 v,
                 ~w(id vehicle_id display_name vin state access_type granular_access in_service option_codes color)
               )}
            end)

          Enum.each(vehicles, fn {vin, vehicle} ->
            car = Repo.one(from car in Car, where: car.vin == ^vin, lock: "FOR UPDATE")
            car = car || insert_vehicle!(vehicle)
            existing = Repo.get_by(UserCar, car_id: car.id)
            binding = Accounts.bind_exclusive!(current, car, current.id)

            if is_nil(existing),
              do: binding |> Ecto.Changeset.change(source: "fleet") |> Repo.update!()
          end)

          vins = Map.keys(vehicles)

          removed =
            Repo.all(
              from b in UserCar,
                join: car in Car,
                on: car.id == b.car_id,
                where: b.user_id == ^current.id and b.source == "fleet" and car.vin not in ^vins,
                select: b.id
            )

          Repo.delete_all(from b in UserCar, where: b.id in ^removed)
          if removed != [], do: Accounts.delete_user_sessions(current)
          # Each account has its own encrypted access and refresh tokens.
          case Repo.get_by(Connection, authorized_by_id: current.id) do
            nil -> %Connection{}
            connection -> connection
          end
          |> Ecto.Changeset.change(
            Map.merge(attrs, %{vehicles: vehicles, authorized_by_id: current.id})
          )
          |> Repo.insert_or_update!()
        end)

      case result do
        {:ok, connection} ->
          if Process.whereis(TeslaMate.Vehicles) do
            Enum.each(connected_cars(user), &TeslaMate.Vehicles.ensure_started/1)
          end

          {:ok, connection}

        error ->
          error
      end
    else
      false -> {:error, :permission_denied}
      {:error, _} = error -> error
      _ -> {:error, :invalid_response}
    end
  end

  def connect(_, _, _), do: {:error, :invalid_response}

  @doc false
  def inventory(%Connection{access: token}), do: list_vehicles(token, 1, [])

  # Follow only page numbers on the configured regional Fleet API. A failed
  # or partial listing must never detach vehicles from the previous grant.
  defp list_vehicles(access, page, acc) when page <= 100 do
    path = if page == 1, do: "/api/1/vehicles", else: "/api/1/vehicles?page=#{page}"

    with {:ok, %{"response" => vehicles} = response} when is_list(vehicles) <-
           Client.request(:get, path, access),
         true <- Enum.all?(vehicles, &valid_vehicle?/1) do
      pagination = response["pagination"] || %{}
      next = pagination["next"]
      pages = pagination["pages"]
      acc = [vehicles | acc]

      cond do
        (next == nil and pages == nil) or (pages == page and next == nil) ->
          {:ok, Enum.concat(Enum.reverse(acc))}

        (pages == nil or (is_integer(pages) and pages > page)) and
          next in [page + 1, Integer.to_string(page + 1)] and vehicles != [] ->
          list_vehicles(access, page + 1, acc)

        page == 1 and pages == 0 and vehicles == [] ->
          {:ok, []}

        true ->
          {:error, :invalid_response}
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_response}
    end
  end

  defp list_vehicles(_, _, _), do: {:error, :invalid_response}

  defp insert_vehicle!(%{"id" => eid, "vehicle_id" => vid, "vin" => vin} = vehicle)
       when is_integer(eid) and is_integer(vid) and eid > 0 and vid > 0 do
    smart = TeslaMate.Vehicles.ActivityWindow.smart?()
    defaults = TeslaMate.Settings.CarSettings.defaults()

    %Car{
      fleet_api: true,
      settings: %{
        defaults
        | use_streaming_api: false,
          enabled: smart or defaults.enabled,
          polling_interval: if(smart, do: 0, else: 30)
      }
    }
    |> Car.changeset(%{eid: eid, vid: vid, vin: vin, name: vehicle["display_name"]})
    |> Repo.insert()
    |> case do
      {:ok, car} -> car
      _ -> Repo.rollback(:invalid_response)
    end
  end

  defp insert_vehicle!(_), do: Repo.rollback(:invalid_response)

  def disconnect(%User{} = user) do
    Repo.transaction(fn ->
      current =
        Repo.one(
          from u in User, where: u.id == ^user.id and u.status == :active, lock: "FOR UPDATE"
        )

      if is_nil(current), do: Repo.rollback(:permission_denied)
      Repo.delete_all(from c in Connection, where: c.authorized_by_id == ^current.id)
      Repo.delete_all(from b in UserCar, where: b.user_id == ^current.id and b.source == "fleet")
      Accounts.delete_user_sessions(current)
      :ok
    end)
  end

  def with_token(fun) when is_function(fun, 1) do
    case connection() do
      %Connection{authorized_by_id: id} when not is_nil(id) ->
        with_token(Accounts.get_user(id), fun)

      _ ->
        {:error, :not_connected}
    end
  end

  def with_token(%User{} = user, fun) when is_function(fun, 1),
    do: with_grant(user, fn grant -> fun.(grant.access) end)

  def with_token(_, _), do: {:error, :permission_denied}

  def with_grant(%User{} = user, fun) when is_function(fun, 1) do
    result =
      Repo.transaction(fn ->
        # Always lock users before connections, matching OAuth and session changes.
        current =
          Repo.one(
            from u in User, where: u.id == ^user.id and u.status == :active, lock: "FOR SHARE"
          )

        if is_nil(current) or current.auth_version != user.auth_version,
          do: Repo.rollback(:permission_denied)

        case Repo.one(
               from c in Connection, where: c.authorized_by_id == ^current.id, lock: "FOR UPDATE"
             ) do
          nil ->
            Repo.rollback(:not_connected)

          %Connection{reconnect_at: %DateTime{}} ->
            :reconnect

          c ->
            if DateTime.diff(c.expires_at, DateTime.utc_now()) > 300 do
              c
            else
              with {:ok, tokens} <- Client.refresh(c.refresh),
                   {:ok, attrs} <- token_attributes(tokens, c.scopes),
                   {:ok, c} <- Repo.update(Ecto.Changeset.change(c, attrs)) do
                c
              else
                # Only a failed refresh (not an API or network error) marks
                # the grant. Commit the flag to suppress repeated OAuth calls.
                {:error, :authorization_expired} ->
                  c |> Ecto.Changeset.change(reconnect_at: DateTime.utc_now()) |> Repo.update!()
                  :reconnect

                {:error, reason} ->
                  Repo.rollback(reason)
              end
            end
        end
      end)

    case result do
      {:ok, %Connection{} = grant} -> fun.(grant)
      {:error, _} = error -> error
      _ -> {:error, :authorization_expired}
    end
  end

  def with_grant(_, _), do: {:error, :permission_denied}

  def reconnect_required?(%User{} = user) do
    Repo.exists?(
      from c in Connection, where: c.authorized_by_id == ^user.id and not is_nil(c.reconnect_at)
    )
  end

  def refresh_if_needed do
    users =
      Repo.all(
        from c in Connection,
          join: u in User,
          on: u.id == c.authorized_by_id,
          where:
            u.status == :active and is_nil(c.reconnect_at) and
              c.expires_at < ^DateTime.add(DateTime.utc_now(), 600),
          select: u
      )

    Enum.reduce(users, :ok, fn user, previous ->
      case with_token(user, fn _ -> :ok end) do
        :ok -> previous
        error -> error
      end
    end)
  end

  # Network calls run outside the transaction. Check the exact grant as
  # well as the login session at each boundary, including before disclosure.
  def current_grant(%User{id: uid}, session, %Connection{id: gid, updated_at: version}, vin) do
    with %User{id: ^uid} = user <- Accounts.get_user_by_session_token(session),
         true <-
           Repo.exists?(
             from c in Connection,
               where: c.id == ^gid and c.authorized_by_id == ^uid and c.updated_at == ^version
           ),
         true <- is_nil(vin) or known_vehicle(user, vin) == :ok do
      :ok
    else
      _ -> {:error, :invalid_state}
    end
  end

  def check_vehicle(user, vin, session) do
    with :ok <- known_vehicle(user, vin) do
      with_grant(user, fn grant ->
        with :ok <- current_grant(user, session, grant, vin),
             {:ok, status} <-
               Client.request(:post, "/api/1/vehicles/fleet_status", grant.access, %{
                 "vins" => [vin]
               }),
             :ok <- current_grant(user, session, grant, vin),
             {:ok, config} <-
               Client.request(
                 :get,
                 "/api/1/vehicles/" <> vin <> "/fleet_telemetry_config",
                 grant.access
               ),
             :ok <- current_grant(user, session, grant, vin) do
          {:ok,
           %{
             "status" => status["response"] || status,
             "configuration" => config["response"] || config
           }}
        end
      end)
    end
  end

  def configure_vehicle(user, vin, interval, groups, session)
      when interval in [5, 10, 30, 60, 300] do
    alias TeslaMate.TeslaFleet.Signals

    with :ok <- known_vehicle(user, vin),
         true <- Signals.options_valid?(groups),
         true <- "location" not in groups or Signals.location_authorized?(vin),
         {:ok, c} <- Config.get(),
         host when is_binary(host) and byte_size(host) > 0 <- c["telemetry_host"],
         port when is_integer(port) and port in 1..65535 <- c["telemetry_port"],
         ca when is_binary(ca) <- c["telemetry_ca"],
         true <- String.contains?(ca, "BEGIN CERTIFICATE") do
      with_grant(user, fn grant ->
        with :ok <- current_grant(user, session, grant, vin),
             {:ok, status} <-
               Client.request(:post, "/api/1/vehicles/fleet_status", grant.access, %{
                 "vins" => [vin]
               }),
             :ok <- current_grant(user, session, grant, vin) do
          info = get_in(status["response"] || status, ["vehicle_info", vin]) || %{}

          config = %{
            "hostname" => host,
            "port" => port,
            "ca" => ca,
            "fields" =>
              Signals.configure(
                Readings.field_config_for_vehicle(interval, info),
                groups,
                interval
              )
          }

          with {:ok, result} <- Client.configure(vin, grant.access, config),
               :ok <- current_grant(user, session, grant, vin),
               do: {:ok, result}
        end
      end)
    else
      {:error, _} = error -> error
      _ -> {:error, :receiver_not_configured}
    end
  end

  def known_vehicle(%User{} = user, vin) when is_binary(vin) do
    if Accounts.active?(user) and Regex.match?(~r/^[A-HJ-NPR-Z0-9]{17}$/, vin) do
      case connection(user) do
        %Connection{vehicles: vehicles} ->
          if Map.has_key?(vehicles, vin) and
               Repo.exists?(
                 from car in Car,
                   join: b in UserCar,
                   on: b.car_id == car.id,
                   where:
                     car.vin == ^vin and b.user_id == ^user.id and is_nil(car.account_archived_at)
               ), do: :ok, else: {:error, :unknown_vehicle}

        _ ->
          {:error, :not_connected}
      end
    else
      {:error, :unknown_vehicle}
    end
  end

  def known_vehicle(_, _), do: {:error, :unknown_vehicle}

  # Receiver-only authorization: the VIN must belong to an active account with
  # both an official Tesla grant and the exclusive platform binding.
  def known_vehicle(vin) when is_binary(vin) do
    allowed =
      Repo.exists?(
        from car in Car,
          join: b in UserCar,
          on: b.car_id == car.id,
          join: u in User,
          on: u.id == b.user_id,
          join: c in Connection,
          on: c.authorized_by_id == u.id,
          where:
            car.vin == ^vin and is_nil(car.account_archived_at) and u.status == :active and
              is_nil(u.deletion_scheduled_at) and fragment("jsonb_exists(?, ?)", c.vehicles, ^vin)
      )

    if allowed, do: :ok, else: {:error, :unknown_vehicle}
  end

  def known_vehicle(_), do: {:error, :unknown_vehicle}

  def fleet_collector?(id),
    do: Repo.exists?(from car in Car, where: car.eid == ^id and car.fleet_api)

  # Event-driven installations use the owner's official grant even when
  # historical TeslaMate rows still contain legacy API identifiers.
  def active_snapshot(%Car{id: id, vin: vin}, deadline) do
    owner =
      Repo.one(
        from car in Car,
          join: settings in assoc(car, :settings),
          join: b in UserCar,
          on: b.car_id == car.id,
          join: u in User,
          on: u.id == b.user_id,
          where:
            car.id == ^id and car.vin == ^vin and is_nil(car.account_archived_at) and
              settings.enabled and u.status == :active and is_nil(u.deletion_scheduled_at),
          select: u
      )

    with %User{} = user <- owner,
         true <- DateTime.before?(DateTime.utc_now(), deadline),
         :ok <- known_vehicle(user, vin) do
      with_grant(user, fn grant ->
        path = "/api/1/vehicles/" <> vin

        scopes = Scopes.effective(grant)

        with true <-
               "vehicle_device_data" in scopes and Scopes.location?(scopes, grant.vehicles[vin]),
             true <- DateTime.before?(DateTime.utc_now(), deadline),
             true <- CloudStatus.current?(user, grant, id, vin),
             {:ok, %{"response" => %{"vin" => ^vin, "state" => "online"} = status}} <-
               Client.request(:get, path, grant.access),
             true <-
               status["in_service"] != true and Scopes.location?(scopes, status),
             true <- CloudStatus.current?(user, grant, id, vin),
             true <- DateTime.before?(DateTime.utc_now(), deadline),
             {:ok, %{"response" => %{"vin" => ^vin} = body}} <-
               Client.request(
                 :get,
                 path <>
                   "/vehicle_data?endpoints=charge_state%3Bclimate_state%3Bdrive_state%3Bvehicle_config%3Bvehicle_state%3Blocation_data",
                 grant.access
               ),
             true <- CloudStatus.current?(user, grant, id, vin),
             true <- DateTime.before?(DateTime.utc_now(), deadline) do
          TeslaMate.Api.validate_snapshot({:ok, TeslaApi.Vehicle.result(body)})
        else
          {:error, _} = error ->
            error

          {:ok, %{"response" => %{"vin" => ^vin, "state" => state}}}
          when state in ["offline", "asleep"] ->
            if CloudStatus.current?(user, grant, id, vin),
              do: CloudStatus.record(id, state, DateTime.utc_now())

            {:error, :resting}

          _ ->
            {:error, :permission_denied}
        end
      end)
    else
      _ -> {:error, :permission_denied}
    end
  end

  def collector_vehicle(id, with_state?) do
    owner =
      Repo.one(
        from car in Car,
          join: b in UserCar,
          on: b.car_id == car.id,
          join: u in User,
          on: u.id == b.user_id,
          where: car.eid == ^id and car.fleet_api and u.status == :active,
          select: {u, car.vin}
      )

    with {%User{} = user, vin} <- owner,
         :ok <- known_vehicle(user, vin) do
      with_grant(user, fn grant ->
        access = grant.access
        location = Scopes.location?(Scopes.effective(grant), grant.vehicles[vin])
        sections = ~w(charge_state climate_state drive_state vehicle_config vehicle_state)
        sections = if location, do: sections ++ ["location_data"], else: sections

        path =
          "/api/1/vehicles/" <>
            vin <>
            if(with_state?,
              do:
                "/vehicle_data?" <> URI.encode_query(%{"endpoints" => Enum.join(sections, ";")}),
              else: ""
            )

        case Client.request(:get, path, access) do
          {:ok, %{"response" => %{"vin" => ^vin} = vehicle}} ->
            {:ok, TeslaApi.Vehicle.result(vehicle)}

          {:error, :rate_limited} ->
            {:error, :too_many_request, 300}

          {:error, :permission_denied} ->
            {:error, :too_many_request, 900}

          {:error, {:http, 408}} ->
            {:error, :vehicle_unavailable}

          {:error, :authorization_expired} ->
            {:error, :not_signed_in}

          {:error, _} ->
            {:error, :unknown}

          _ ->
            {:error, :unknown}
        end
      end)
    else
      _ -> {:error, :not_signed_in}
    end
  end

  def error_message(:invalid_scope), do: "所选权限无效，请重新选择"
  def error_message(:not_configured), do: "尚未配置 Tesla 开发者应用"
  def error_message(:not_connected), do: "请先通过 Tesla 官网授权"
  def error_message(:archived_vehicle), do: "该车辆历史已归档，仅管理员可见。如需重新授权，请联系管理员"
  def error_message(:invalid_state), do: "授权会话已过期或不匹配，请重新发起登录"
  def error_message(:authorization_expired), do: "Tesla 未接受本次访问凭据，请在「Tesla 连接」核对账号授权状态"
  def error_message(:permission_denied), do: "Tesla 拒绝访问，请检查应用权限、区域或账户额度"
  def error_message(:rate_limited), do: "Tesla 请求频率受限，请稍后重试"
  def error_message(:vehicle_already_bound), do: "车辆已有所属账号。请由管理员核实归属后处理，现有授权未被覆盖"
  def error_message(:unknown_vehicle), do: "该车辆未授权或尚未录入本系统"
  def error_message(:proxy_not_configured), do: "遥测配置服务尚未就绪"
  def error_message(:receiver_not_configured), do: "遥测接收服务尚未配置"
  def error_message(:network_error), do: "无法连接 Tesla 服务，请稍后重试"
  def error_message({:http, status}), do: "Tesla 服务返回 HTTP #{status}，请稍后重试"
  def error_message(_), do: "Tesla 接入未完成，请重新检查授权"

  defp token_attributes(tokens, previous_scopes \\ []) do
    with access when is_binary(access) and byte_size(access) > 0 <- tokens["access_token"],
         refresh when is_binary(refresh) and byte_size(refresh) > 0 <- tokens["refresh_token"],
         expires when is_integer(expires) and expires > 0 and expires <= 31_536_000 <-
           tokens["expires_in"] do
      scopes = Scopes.granted(tokens, previous_scopes)

      {:ok,
       %{
         access: access,
         refresh: refresh,
         reconnect_at: nil,
         expires_at: DateTime.add(DateTime.utc_now(), expires),
         scopes: scopes
       }}
    else
      _ -> {:error, :invalid_response}
    end
  end

  defp valid_vehicle?(%{"vin" => vin}) when is_binary(vin),
    do: Regex.match?(~r/^[A-HJ-NPR-Z0-9]{17}$/, vin)

  defp valid_vehicle?(_), do: false
  defp hash(value), do: :crypto.hash(:sha256, value)
end
