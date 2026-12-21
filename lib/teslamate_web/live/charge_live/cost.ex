defmodule TeslaMateWeb.ChargeLive.Cost do
  use TeslaMateWeb, :live_view

  alias TeslaMate.{Accounts, ChargeCosts, Fleet, Repo}
  alias TeslaMate.Locations.{GeoFence, Address}
  alias TeslaMate.Log.ChargingProcess

  on_mount {TeslaMateWeb.InitAssigns, :locale}

  @impl true
  def mount(%{"id" => id} = params, _session, socket) do
    legacy = socket.assigns.live_action != :bill

    case ChargeCosts.get(socket.assigns.current_user, id) do
      %ChargingProcess{end_date: nil} when not legacy ->
        {:ok,
         socket |> put_flash(:error, bill_error(:in_progress)) |> redirect(to: ~p"/charging")}

      %ChargingProcess{} = charge ->
        {:ok,
         socket
         |> assign(
           page_title: gettext("Charge Cost"),
           legacy: legacy,
           notification: nil,
           revision: 0,
           params: Map.take(params, ~w(days page kind))
         )
         |> load_charge(charge)
         |> TeslaMateWeb.VisibleRefresh.attach(&check_access/1, 30_000)}

      nil ->
        {:ok, unavailable(socket)}
    end
  end

  @impl true
  def handle_params(_params, uri, socket) do
    {link, source} =
      if socket.assigns.legacy do
        return_link(get_connect_params(socket)["referrer"], uri)
      else
        {~p"/charging/#{socket.assigns.charge.id}?#{socket.assigns.params}", nil}
      end

    {:noreply, assign(socket, redirect_to: link, return_host: source)}
  end

  @impl true
  def handle_event(event, _, %{assigns: %{conflict?: true}} = socket)
      when event in ["quote", "recover_quote", "save"],
      do: {:noreply, socket}

  def handle_event(event, %{"charging_process" => params} = payload, socket)
      when event in ["quote", "recover_quote"] and is_map(params) do
    charge = socket.assigns.charge

    cond do
      not Accounts.can_access_car?(socket.assigns.current_user, charge.car_id) ->
        {:noreply, unavailable(socket)}

      event == "recover_quote" and payload["bill_base"] != ChargeCosts.draft_base(charge) ->
        {:noreply,
         assign(socket, error: bill_error(:conflict), conflict?: true, notification: nil)}

      true ->
        draft = Map.take(params, ~w(cost mode fee))

        # Switching modes must clear a prefilled total. A recovered draft
        # already contains the unit price the user entered in that mode.
        draft =
          if event == "quote" and draft["mode"] != socket.assigns.draft["mode"],
            do: Map.merge(draft, %{"cost" => "", "fee" => ""}),
            else: draft

        {:noreply, quote_draft(socket, draft)}
    end
  end

  def handle_event("save", %{"charging_process" => params}, socket) when is_map(params) do
    %{current_user: user, charge: charge, legacy: legacy} = socket.assigns

    case ChargeCosts.save_bill(user, charge, params, legacy) do
      {:ok, updated} ->
        id = make_ref()
        Process.send_after(self(), {:remove_notification, id}, 2500)

        {:noreply, socket |> load_charge(updated) |> assign(notification: id)}

      {:error, :forbidden} ->
        {:noreply, unavailable(socket)}

      {:error, :conflict} ->
        {:noreply,
         assign(socket, error: bill_error(:conflict), conflict?: true, notification: nil)}

      {:error, reason} ->
        {:noreply,
         socket
         |> quote_draft(Map.take(params, ~w(cost mode fee)))
         |> assign(error: bill_error(reason))}
    end
  end

  def handle_event("read_latest", _, socket) do
    case ChargeCosts.get(socket.assigns.current_user, socket.assigns.charge.id) do
      nil -> {:noreply, unavailable(socket)}
      charge -> {:noreply, load_charge(socket, charge)}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  @impl true
  def handle_info({:remove_notification, id}, %{assigns: %{notification: id}} = socket),
    do: {:noreply, assign(socket, notification: nil)}

  def handle_info({:remove_notification, _}, socket), do: {:noreply, socket}

  defp check_access(socket) do
    if Accounts.can_access_car?(socket.assigns.current_user, socket.assigns.charge.car_id),
      do: socket,
      else: unavailable(socket)
  end

  defp unavailable(socket),
    do: socket |> put_flash(:error, "记录不存在或你已没有修改权限。") |> redirect(to: ~p"/charging")

  defp load_charge(socket, charge) do
    charge = Repo.preload(charge, [:address, :geofence, :car, :position])
    amount = if charge.cost, do: Decimal.to_string(charge.cost, :normal)

    socket
    |> assign(
      charge: charge,
      billed: ChargeCosts.billed_energy(charge),
      points: points(charge.position),
      conflict?: false,
      revision: socket.assigns.revision + 1
    )
    |> quote_draft(%{"mode" => "total", "cost" => amount, "fee" => ""})
  end

  defp quote_draft(socket, draft) do
    {total, error} =
      case ChargeCosts.quote_bill(socket.assigns.charge, draft) do
        {:ok, amount} -> {amount, nil}
        {:error, :rate_required} -> {nil, nil}
        {:error, reason} -> {nil, bill_error(reason)}
      end

    safe =
      Map.new(draft, fn {name, value} ->
        {name, if(is_binary(value) or is_number(value), do: value)}
      end)

    assign(socket, draft: safe, total: total, error: error, notification: nil)
  end

  defp bill_error(:energy), do: "缺少有效的充电电量，请直接填写账单总额。"
  defp bill_error(:minutes), do: "缺少有效的充电时长，请直接填写账单总额。"
  defp bill_error(:in_progress), do: "充电结束后才可填写账单。"
  defp bill_error(:rate_required), do: "请输入单价后再保存。"
  defp bill_error(:mode), do: "请选择有效的计费方式。"
  defp bill_error(:conflict), do: "费用或计费数据已更改，请读取最新记录后再编辑。"
  defp bill_error(:overflow), do: "金额超过可保存范围。"
  defp bill_error(_), do: "请填写有效数字。总额与附加费最多两位小数，单价最多六位。"

  defp points(%{latitude: %Decimal{} = lat, longitude: %Decimal{} = lng}) do
    Jason.encode!([%{latitude: Decimal.to_float(lat), longitude: Decimal.to_float(lng)}])
  end

  defp points(_), do: nil

  defp location(%{geofence: %GeoFence{name: name}}), do: name

  defp location(%{address: %Address{name: name, road: road, house_number: no, city: city}}) do
    [name || [road, no], city] |> List.flatten() |> Enum.reject(&is_nil/1) |> Enum.join(", ")
  end

  defp location(_), do: "未知位置"

  # Old Grafana dashboards link directly to this editor. Label an external
  # return destination explicitly, never navigate there automatically.
  defp return_link(link, uri) when is_binary(link) and link != uri do
    with {:ok, %URI{scheme: scheme, host: host, userinfo: nil} = url}
         when scheme in ["http", "https"] and is_binary(host) and host != "" <- URI.new(link) do
      current = URI.parse(uri)
      external? = {scheme, host, url.port} != {current.scheme, current.host, current.port}
      {link, if(external?, do: host)}
    else
      _ -> {~p"/dashboard", nil}
    end
  end

  defp return_link(_, _), do: {~p"/dashboard", nil}
end
