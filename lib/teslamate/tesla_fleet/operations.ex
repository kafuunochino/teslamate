defmodule TeslaMate.TeslaFleet.Operations do
  @moduledoc "An interactive, account-bound Fleet request. There is no enqueue, automatic wake or replay."
  alias TeslaMate.{Accounts, Repo, TeslaFleet}
  alias TeslaMate.Accounts.{User, Security}

  alias TeslaMate.TeslaFleet.{
    Arguments,
    Audit,
    Catalog,
    Client,
    Config,
    Connection,
    Endpoints,
    Scopes
  }

  alias TeslaMateWeb.Endpoint
  @salt "fleet-operation-v1"

  def context(user) do
    config =
      case Config.get() do
        {:ok, c} -> c
        _ -> %{}
      end

    grant = TeslaFleet.connection(user)

    %{
      configured: config != %{},
      connected: not is_nil(grant),
      region: config["region"],
      partner: config["partner_enabled"] == true and Accounts.admin?(user),
      proxy: Client.proxy_ready?(config),
      scopes: Scopes.effective(grant),
      vehicles:
        if(grant,
          do:
            Map.new(grant.vehicles, fn {vin, v} ->
              {vin, Map.take(v, ["granular_access", "access_type"])}
            end),
          else: %{}
        ),
      ids: TeslaFleet.connected_cars(user) |> Enum.map(& &1.id)
    }
  end

  def available(op, ctx, car) do
    cond do
      not ctx.configured ->
        :not_configured

      not ctx.connected ->
        :not_connected

      op.target == :vehicle and
          (is_nil(car) or car.id not in ctx.ids or is_nil(ctx.vehicles[car.vin])) ->
        :unknown_vehicle

      not is_nil(op.region) and op.region != ctx.region ->
        :region_unavailable

      op.partner and not ctx.partner ->
        :partner_disabled

      not op.partner and not Enum.any?(op.scopes, &(&1 in ctx.scopes)) ->
        :scope_missing

      op.route == :proxy and not ctx.proxy ->
        :proxy_not_configured

      op.location and not Scopes.location?(ctx.scopes, ctx.vehicles[car.vin]) ->
        :location_denied

      true ->
        :ok
    end
  end

  def issue(%User{} = user, token, car_id, id) when is_binary(token) do
    with %User{id: uid} when uid == user.id <- Accounts.get_user_by_session_token(token),
         %{id: ^id} = op <- Catalog.fetch(id),
         {:ok, car} <- resolve(user, op, car_id),
         :ok <- available(op, context(user), car),
         %Connection{} = grant <- TeslaFleet.connection(user) do
      payload =
        {binding(user, token, car, op), grant.id, grant.updated_at, :crypto.strong_rand_bytes(24)}

      {:ok, Phoenix.Token.encrypt(Endpoint, @salt, payload)}
    else
      {:error, _} = e -> e
      reason when is_atom(reason) and not is_nil(reason) -> {:error, reason}
      _ -> {:error, :invalid_operation}
    end
  end

  def submit(token, car_id, id, intent, args, verification)
      when is_binary(token) and is_binary(intent) and
             byte_size(intent) < 2048 and is_map(verification) do
    with %User{} = user <- Accounts.get_user_by_session_token(token),
         %{id: ^id} = op <- Catalog.fetch(id),
         {:ok, car} <- resolve(user, op, car_id),
         bound = binding(user, token, car, op),
         {:ok, {^bound, conn_id, version, nonce}} <-
           Phoenix.Token.decrypt(Endpoint, @salt, intent, max_age: 180),
         %Connection{id: ^conn_id, updated_at: ^version} <- TeslaFleet.connection(user),
         :ok <- permitted(op, context(user), car),
         {:ok, params} <- Arguments.cast(op, args),
         :ok <- confirm(user, token, op, verification) do
      Audit.run(user.id, car && car.id, op, nonce, fn ->
        TeslaFleet.with_grant(user, fn grant ->
          with true <- grant.id == conn_id,
               :ok <- current(user, token, car, op),
               :ok <- permitted(op, context(user), car) do
            Endpoints.call(user, token, grant, car, op, params)
          else
            false -> {:error, :invalid_state}
            error -> error
          end
        end)
      end)
    else
      {:error, reason} when reason in [:expired, :invalid, :missing] -> {:error, :invalid_intent}
      {:error, _} = e -> e
      _ -> {:error, :invalid_intent}
    end
  end

  def submit(_, _, _, _, _, _), do: {:error, :invalid_intent}

  def current(user, token, car, op) do
    with %User{id: id} when id == user.id <- Accounts.get_user_by_session_token(token),
         {:ok, checked} <- resolve(user, op, car && car.id),
         true <- is_nil(car) or (checked.vin == car.vin and checked.id == car.id) do
      :ok
    else
      _ -> {:error, :invalid_state}
    end
  end

  defp permitted(op, ctx, car) do
    case available(op, ctx, car) do
      :ok -> :ok
      reason -> {:error, reason}
    end
  end

  defp resolve(_, %{target: scope}, _) when scope in [:site, :account], do: {:ok, nil}

  defp resolve(user, _, car_id) do
    with id when is_integer(id) and id > 0 <- Repo.parse_id(car_id, :smallint),
         %TeslaMate.Log.Car{account_archived_at: nil} = car <- Repo.get(TeslaMate.Log.Car, id),
         :ok <- TeslaFleet.known_vehicle(user, car.vin) do
      {:ok, car}
    else
      _ -> {:error, :unknown_vehicle}
    end
  end

  defp binding(user, token, car, op),
    do: {user.id, :crypto.hash(:sha256, token), car && car.id, op.id}

  defp confirm(_, _, %{kind: :read}, _), do: :ok

  defp confirm(user, token, op, data) do
    cond do
      data["confirmed"] != "yes" ->
        {:error, :confirmation_required}

      op.destructive and data["phrase"] != "清除车机数据" ->
        {:error, :confirmation_required}

      not op.sensitive ->
        :ok

      not is_binary(data["password"]) or byte_size(data["password"]) not in 1..256 ->
        {:error, :verification_required}

      not is_binary(data["code"] || "") ->
        {:error, :verification_required}

      true ->
        case Security.authorize_password_change(user, token, data["password"], data["code"] || "") do
          :ok -> :ok
          {:error, :rate_limited} -> {:error, :verification_limited}
          _ -> {:error, :verification_required}
        end
    end
  end

  @errors %{
    invalid_operation: "请选择可用的操作",
    invalid_intent: "操作已过期、切换了车辆或授权已改变，请重新选择",
    scope_missing: "尚未获得相应 Tesla 权限，请在连接页勾选并重新授权",
    location_denied: "未获得位置权限，或车主已隐藏私人位置",
    partner_disabled: "仅限已开通此接口且显式启用合作伙伴模式的管理员",
    region_unavailable: "该服务暂未在当前区域开放",
    invalid_arguments: "参数格式不正确",
    invalid_schedule: "请至少启用一个时刻，并填写相应的时间",
    invalid_coordinates: "经纬度需要成对填写",
    invalid_temperature: "温度请按 0.5°C 为单位调整",
    invalid_tariff: "电价表缺少有效的季节费率配置",
    invalid_date_range: "请填写完整的起止日期，间隔不超过 366 天",
    confirmation_required: "请核对车辆和操作后确认",
    verification_required: "请核对本站密码和两步验证码",
    verification_limited: "验证次数已达上限，请稍后再试",
    already_sent: "本次操作已提交，请查看操作记录",
    in_progress: "上一项操作仍在处理中，请稍候",
    cooldown: "操作间隔过短。请先确认上一项操作的结果",
    asleep: "车辆正在休眠或离线，未请求唤醒，也不会自动重试",
    in_service: "车辆正在服务中，暂不发送控制指令",
    key_missing: "未确认车辆钥匙配对，请在 Tesla App 添加本应用的虚拟钥匙",
    signed_unsupported: "此车要求签名，当前 Tesla 官方签名代理尚不支持这条命令",
    vehicle_rejected: "车辆未接受操作，请确认驻车、车辆配置和车机状态",
    network_error: "服务连接中断，请先核实实际状态。系统不会自动重发",
    unknown_result: "未能确认结果，请在车机或 Tesla App 核对。系统不会自动重发",
    invalid_response: "服务未返回可确认的结果，请核实实际状态",
    no_cache: "Tesla 尚无这辆车的缓存记录",
    cache_unsupported: "该车暂不支持 Tesla 云端缓存",
    site_denied: "该能源站点不在当前 Tesla 授权内",
    invalid_invoice: "发票已失效，请重新获取充电明细",
    proxy_not_configured: "官方签名代理尚未配置"
  }
  def message({:field, label}), do: "请检查「#{label}」"
  def message({:http, 408}), do: "车辆没有及时响应，未自动重试"
  def message({:http, 412}), do: "车辆或固件不满足此操作的条件"
  def message({:http, 402}), do: "Tesla 接口额度不足，请检查开发者账单"
  def message({:http, 404}), do: "当前车辆、区域或账户没有这项记录"
  def message(reason), do: @errors[reason] || TeslaFleet.error_message(reason)
end
