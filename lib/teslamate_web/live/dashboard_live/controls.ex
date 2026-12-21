defmodule TeslaMateWeb.DashboardLive.Controls do
  use TeslaMateWeb, :live_view
  alias TeslaMate.{Accounts, Fleet}
  alias TeslaMate.Accounts.Security
  alias TeslaMate.TeslaFleet.{Audit, Catalog, Invoice, Operations}
  alias TeslaMateWeb.FleetResult

  @impl true
  def mount(_, _, socket) do
    groups = Catalog.groups()
    ops = Catalog.all()

    {:ok,
     assign(socket,
       page_title: "车辆控制",
       groups: groups,
       ops: ops,
       names: Map.new(ops, &{&1.id, &1.label}),
       busy: false,
       pending: nil,
       search: "",
       selected: nil,
       intent: nil,
       error: nil,
       result: nil,
       invoices: [],
       two_factor: Security.enabled?(socket.assigns.current_user)
     )}
  end

  @impl true
  def handle_params(params, _, socket) do
    user = socket.assigns.current_user
    {cars, car} = Fleet.resolve_vehicle(user, params["car"])
    id = car && car.id
    op = Catalog.fetch(params["action"])

    group =
      cond do
        op != nil -> op.group
        Catalog.group(params["group"]) -> params["group"]
        true -> "vehicle"
      end

    socket =
      socket
      |> assign(
        car: car,
        cars: cars,
        car_id: id,
        group: group,
        search: "",
        selected: nil,
        error: nil,
        intent: nil,
        result: nil,
        invoices: [],
        ctx: Operations.context(user)
      )
      |> history()

    # A link is only a shortcut to a form. Mount and reconnect never submit.
    if op && !socket.assigns.busy && (is_nil(params["car"]) or to_string(id) == params["car"]),
      do: {:noreply, choose(socket, op)},
      else: {:noreply, socket}
  end

  @impl true
  def handle_event("select_vehicle", %{"vehicle" => %{"id" => id}}, socket),
    do: {:noreply, push_patch(socket, to: ~p"/controls?car=#{id}&group=#{socket.assigns.group}")}

  def handle_event("search", %{"q" => text}, socket) when is_binary(text),
    do: {:noreply, assign(socket, search: String.slice(text, 0, 64))}

  def handle_event("close", _, %{assigns: %{busy: false}} = socket),
    do:
      {:noreply,
       assign(socket, selected: nil, error: nil, intent: nil, result: nil, invoices: [])}

  def handle_event("choose", %{"id" => name}, %{assigns: %{busy: false}} = socket) do
    case Catalog.fetch(name) do
      nil -> {:noreply, socket}
      op -> {:noreply, choose(socket, op)}
    end
  end

  def handle_event(
        "submit",
        %{"intent" => ticket} = params,
        %{assigns: %{selected: %{id: id}, intent: ticket, busy: false, car_id: car_id}} = socket
      )
      when is_binary(ticket) do
    token = socket.assigns.current_user_session_token
    args = params["arguments"] || %{}
    verification = params["verification"] || %{}
    tag = make_ref()

    {:noreply,
     socket
     |> assign(busy: true, pending: tag, intent: nil, error: nil)
     |> start_async({:submit, tag, car_id, id}, fn ->
       Operations.submit(token, car_id, id, ticket, args, verification)
     end)}
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  @impl true
  def handle_async({:submit, tag, car_id, id}, outcome, %{assigns: %{pending: tag}} = socket) do
    %{current_user: user, current_user_session_token: token, car: car} = socket.assigns

    socket =
      socket |> assign(busy: false, pending: nil, ctx: Operations.context(user)) |> history()

    selected = socket.assigns.selected

    cond do
      is_nil(Accounts.get_user_by_session_token(token)) ->
        {:noreply, redirect(socket, to: "/sign_in")}

      car_id != socket.assigns.car_id or is_nil(selected) or selected.id != id ->
        {:noreply, socket}

      Operations.available(selected, socket.assigns.ctx, car) != :ok ->
        {:noreply, assign(socket, error: "授权状态已变更，请重新核实操作记录")}

      true ->
        case outcome do
          {:ok, {:ok, data}} ->
            invoices =
              if id == "charging_history", do: Invoice.links(data, user, token, car), else: []

            {:noreply,
             assign(socket,
               result: %{at: DateTime.utc_now(), data: FleetResult.sections(data)},
               invoices: invoices
             )}

          {:ok, {:error, reason}} ->
            {:noreply, assign(socket, error: Operations.message(reason))}

          _ ->
            {:noreply, assign(socket, error: Operations.message(:unknown_result))}
        end
    end
  end

  defp choose(socket, op) do
    %{current_user: user, current_user_session_token: token, car_id: id} = socket.assigns
    socket = assign(socket, selected: op, error: nil, intent: nil, result: nil, invoices: [])

    case Operations.issue(user, token, id, op.id) do
      {:ok, ticket} -> assign(socket, intent: ticket)
      {:error, reason} -> assign(socket, error: Operations.message(reason))
    end
  end

  defp history(socket) do
    %{current_user: user, car_id: id} = socket.assigns
    assign(socket, history: Audit.recent(user.id, id))
  end

  defp show_camera?(group, search) do
    case String.downcase(String.trim(search)) do
      "" -> group in ["security", "vehicle"]
      q -> String.contains?("实时摄像头 远程看车 实时视频 哨兵模式 录像 live camera sentry", q)
    end
  end

  defp sentry_manual(%{model: model}) when model in ~w(3 Y S X y s x) do
    "https://www.tesla.cn/ownersmanual/model#{String.downcase(model)}/zh_cn/GUID-56703182-8191-4DAE-AF07-2FDC0EB64663.html"
  end

  defp sentry_manual(_), do: "https://www.tesla.cn/support/vehicle-safety-security-features"

  defp filtered(ops, group, search) do
    case String.trim(search) |> String.downcase() do
      "" ->
        Enum.filter(ops, &(&1.group == group))

      q ->
        Enum.filter(
          ops,
          &String.contains?(
            String.downcase(&1.label <> " " <> &1.id <> " " <> elem(Catalog.group(&1.group), 1)),
            q
          )
        )
    end
  end

  defp button_label(%{kind: :read}), do: "向 Tesla 查询一次"
  defp button_label(%{id: "wake_up"}), do: "确认唤醒一次"
  defp button_label(_), do: "确认执行"
  defp state(%{state: "ok"}), do: "已受理"
  defp state(%{state: "failed"}), do: "未成功"

  defp state(%{state: "pending", at: at}),
    do: if(DateTime.diff(DateTime.utc_now(), at) > 180, do: "结果未知", else: "处理中")

  defp state(_), do: "结果未知"
  defp hint(%{kind: :read, online: true}), do: "需在线"
  defp hint(%{kind: :read}), do: "查询"
  defp hint(%{sensitive: true}), do: "安全验证"
  defp hint(%{route: :proxy}), do: "签名控制"
  defp hint(_), do: "需确认"

  defp type(:integer), do: "number"
  defp type(t) when t in [:pin, :password], do: "password"
  defp type(t) when t in [:date, :time, :number], do: to_string(t)
  defp type(_), do: "text"
end
