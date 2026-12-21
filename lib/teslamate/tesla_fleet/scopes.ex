defmodule TeslaMate.TeslaFleet.Scopes do
  @moduledoc """
  Fixed OAuth choices. A requested scope never counts as a granted scope.
  Claims here describe permissions of the access token obtained directly from
  Tesla. They are never used to authenticate a user or select the vehicle.
  """
  @required ~w(openid offline_access vehicle_device_data)
  @choices [
    {"vehicle_location", "车辆位置", "行程路线、停车位置和附近充电站"},
    {"vehicle_cmds", "车辆控制", "车锁、空调、座椅、导航、媒体和驾驶员管理"},
    {"vehicle_charging_cmds", "充电与账单", "启停充电、预约、超充明细和发票"},
    {"user_data", "个人资料", "查看 Tesla 账户信息"},
    {"energy_device_data", "家庭能源", "查看光伏、储能和家用充电设备"},
    {"energy_cmds", "能源设置", "调整 Powerwall 备电、运行模式和电网设置"},
    {"enterprise_management", "企业车队", "仅适用于企业账户的角色和付款人管理"}
  ]
  @optional Enum.map(@choices, &elem(&1, 0))

  def choices, do: @choices
  def default, do: @required ++ ["vehicle_location"]

  def requested(values) when is_list(values) do
    if Enum.all?(values, &(&1 in @optional)) do
      selected = Enum.filter(@optional, &(&1 in values))
      extra = if "energy_cmds" in selected, do: ["energy_device_data"], else: []
      {:ok, Enum.uniq(@required ++ extra ++ selected)}
    else
      {:error, :invalid_scope}
    end
  end

  def requested(_), do: {:error, :invalid_scope}

  def granted(%{"access_token" => access} = tokens, previous) do
    normalize(tokens["scope"]) || claims(access) || previous
  end

  def effective(%{access: access, scopes: scopes}) do
    claims(access) || scopes || []
  end

  def effective(_), do: []

  def location?(scopes, vehicle) do
    "vehicle_location" in scopes and
      not match?(%{"granular_access" => %{"hide_private" => true}}, vehicle)
  end

  defp claims(access) when is_binary(access) do
    with [_, encoded, _] <- String.split(access, ".", parts: 3),
         {:ok, raw} <- Base.url_decode64(encoded, padding: false),
         {:ok, %{"scp" => scopes}} <- Jason.decode(raw) do
      normalize(scopes)
    else
      _ -> nil
    end
  end

  defp claims(_), do: nil
  defp normalize(scopes) when is_binary(scopes), do: String.split(scopes)
  defp normalize(scopes) when is_list(scopes), do: Enum.filter(scopes, &is_binary/1)
  defp normalize(_), do: nil
end
