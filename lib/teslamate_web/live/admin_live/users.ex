defmodule TeslaMateWeb.AdminLive.Users do
  use TeslaMateWeb, :live_view

  alias TeslaMate.{Accounts, Fleet, Log, Repo}
  alias TeslaMate.Accounts.Audit

  @page_size 12
  @audit_defaults %{q: "", action: "", day: ""}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       user_filters: %{q: "", status: ""},
       audit_filters: @audit_defaults,
       user_limit: @page_size,
       claim_limit: @page_size,
       deletion_target: nil,
       new_claim: nil
     )
     |> load([])}
  end

  @impl true
  def handle_event("filter_users", %{"q" => q, "status" => status}, socket)
      when is_binary(q) and status in ["", "active", "disabled", "unbound", "pending"] do
    filters = %{q: String.slice(q, 0, 100), status: status}

    {:noreply,
     assign(socket, user_filters: filters, user_limit: @page_size, deletion_target: nil)}
  end

  def handle_event("more_users", _, socket),
    do: {:noreply, update(socket, :user_limit, &(&1 + @page_size))}

  def handle_event("more_claims", _, socket),
    do: {:noreply, update(socket, :claim_limit, &(&1 + @page_size))}

  def handle_event("filter_audit", %{"q" => q, "action" => action, "day" => day}, socket)
      when is_binary(q) and is_binary(day) and byte_size(day) <= 10 and is_binary(action) do
    action = if List.keymember?(audit_actions(), action, 0), do: action, else: ""
    filters = %{q: String.slice(q, 0, 100), action: action, day: day}
    {:noreply, socket |> assign(:audit_filters, filters) |> load_audit()}
  end

  def handle_event("more_audit", _, socket) do
    case socket.assigns.next_event do
      nil -> {:noreply, socket}
      cursor -> {:noreply, load_audit(socket, cursor)}
    end
  end

  def handle_event("refresh", _, socket), do: {:noreply, load(socket, new_claim: nil)}
  def handle_event("hide_claim", _, socket), do: {:noreply, assign(socket, new_claim: nil)}

  def handle_event("create_claim", %{"claim" => %{"car_id" => car_id, "hours" => hours}}, socket) do
    with hours when hours in [1, 8, 24, 72] <- Repo.parse_id(hours, :integer),
         %Log.Car{} = car <-
           Enum.find(socket.assigns.available, &(&1.id == Repo.parse_id(car_id, :smallint))),
         {:ok, claim, raw_token} <-
           Accounts.create_vehicle_claim(socket.assigns.current_user, car.id, hours: hours) do
      Process.send_after(self(), {:hide_claim, claim.id}, :timer.minutes(5))
      {:noreply, load(socket, new_claim: %{code: raw_token, claim: claim, car: car})}
    else
      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "无法创建认领码：#{access_error(reason)}")}

      _ ->
        {:noreply, put_flash(socket, :error, "请选择未绑定的车辆和有效期")}
    end
  end

  def handle_event("update_user", %{"id" => id} = params, socket) do
    with %Accounts.User{} = target <- Accounts.get_user(id) do
      case Accounts.update_user_access(
             socket.assigns.current_user,
             target,
             Map.take(params, ["role", "status"])
           ) do
        {:ok, _user} ->
          {:noreply, socket |> put_flash(:success, "账号状态已更新") |> load(new_claim: nil)}

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, Accounts.Lifecycle.error_message(reason))}
      end
    else
      nil -> {:noreply, put_flash(socket, :error, "用户不存在")}
    end
  end

  def handle_event("prepare_delete", %{"id" => id}, socket) do
    case {Accounts.authorized_admin?(socket.assigns.current_user), Accounts.get_user(id)} do
      {true, %Accounts.User{is_system_admin: false} = user} ->
        {:noreply, assign(socket, :deletion_target, %{id: user.id, email: user.email})}

      {true, %Accounts.User{is_system_admin: true}} ->
        {:noreply,
         put_flash(socket, :error, Accounts.Lifecycle.error_message(:system_admin_protected))}

      _ ->
        {:noreply, put_flash(socket, :error, "没有删除该账号的权限")}
    end
  end

  def handle_event("cancel_delete", _, socket),
    do: {:noreply, assign(socket, :deletion_target, nil)}

  def handle_event("confirm_delete", %{"confirmation" => params}, socket) when is_map(params) do
    case socket.assigns.deletion_target do
      %{id: id} ->
        case Accounts.Lifecycle.delete_account(
               socket.assigns.current_user,
               socket.assigns.current_user_session_token,
               id,
               params
             ) do
          {:ok, _} ->
            {:noreply,
             socket
             |> put_flash(:success, "账号已删除，车辆历史已保留，仅管理员可见")
             |> load(new_claim: nil, deletion_target: nil)}

          {:error, reason} ->
            {:noreply, put_flash(socket, :error, Accounts.Lifecycle.error_message(reason))}
        end

      nil ->
        {:noreply, put_flash(socket, :error, "请先选择需要删除的账号，再完成二次确认")}
    end
  end

  def handle_event(
        "grant_car",
        %{"binding" => %{"user_id" => user_id, "car_id" => car_id}},
        socket
      ) do
    with %Accounts.User{} = target <- Accounts.get_user(user_id) do
      case Accounts.grant_car(socket.assigns.current_user, target, car_id) do
        {:ok, _binding} ->
          {:noreply, socket |> put_flash(:success, "车辆权限已授予") |> load(new_claim: nil)}

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, "授权失败：#{access_error(reason)}")}
      end
    else
      nil -> {:noreply, put_flash(socket, :error, "用户不存在")}
    end
  end

  def handle_event("revoke_car", %{"user-id" => user_id, "car-id" => car_id}, socket) do
    with %Accounts.User{} = target <- Accounts.get_user(user_id),
         :ok <- Accounts.revoke_car(socket.assigns.current_user, target, car_id) do
      {:noreply, socket |> put_flash(:success, "车辆权限已撤销") |> load(new_claim: nil)}
    else
      nil -> {:noreply, put_flash(socket, :error, "用户不存在")}
      {:error, reason} -> {:noreply, put_flash(socket, :error, "撤销失败：#{access_error(reason)}")}
    end
  end

  def handle_event("revoke_claim", %{"id" => id}, socket) do
    case Accounts.revoke_vehicle_claim(socket.assigns.current_user, id) do
      :ok -> {:noreply, socket |> put_flash(:success, "认领码已撤销") |> load(new_claim: nil)}
      {:error, reason} -> {:noreply, put_flash(socket, :error, "撤销失败：#{access_error(reason)}")}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, put_flash(socket, :error, "无效操作，请刷新后重试")}

  @impl true
  def handle_info({:hide_claim, id}, %{assigns: %{new_claim: %{claim: %{id: id}}}} = socket),
    do: {:noreply, assign(socket, new_claim: nil)}

  def handle_info({:hide_claim, _}, socket), do: {:noreply, socket}

  defp load(socket, extra) do
    actor = socket.assigns.current_user

    if Accounts.authorized_admin?(actor) do
      users = Accounts.list_users(actor)
      cars = Log.list_cars() |> Enum.sort_by(& &1.id)
      bound = users |> Enum.flat_map(& &1.cars) |> MapSet.new(& &1.id)
      available = Enum.reject(cars, &MapSet.member?(bound, &1.id))

      socket
      |> assign(
        page_title: "用户与车辆权限",
        deletion_requires_code: Accounts.Security.enabled?(actor),
        deletion_target: nil,
        users: users,
        cars: cars,
        available: available,
        active: Enum.filter(users, &matches_status?(&1, "active")),
        unbound: Enum.count(users, &matches_status?(&1, "unbound")),
        claims: Accounts.list_vehicle_claims(actor)
      )
      |> assign(extra)
      |> load_audit()
    else
      socket
      |> put_flash(:error, "管理员权限已变化，请重新登录")
      |> redirect(to: "/sign_in")
    end
  end

  defp load_audit(socket, cursor \\ nil) do
    %{current_user: actor, audit_filters: filters} = socket.assigns
    {rows, next} = Audit.page(actor, filters, cursor)
    events = if cursor, do: socket.assigns.audit_events ++ rows, else: rows
    assign(socket, audit_events: events, next_event: next)
  end

  defp matching_users(users, filters) do
    term = filters.q |> String.trim() |> String.downcase()

    Enum.filter(users, fn user ->
      matches_status?(user, filters.status) and
        (term == "" or
           String.contains?(String.downcase(user.name <> " " <> user.email), term) or
           Enum.any?(user.cars, &String.contains?(String.downcase(car_label(&1)), term)))
    end)
  end

  defp matches_status?(user, "unbound"), do: !user.is_system_admin and user.cars == []

  defp matches_status?(user, "active"),
    do: user.status == :active and is_nil(user.deletion_scheduled_at)

  defp matches_status?(user, "disabled"), do: user.status == :disabled
  defp matches_status?(user, "pending"), do: not is_nil(user.deletion_scheduled_at)
  defp matches_status?(_, _), do: true

  defp car_label(car) do
    label = "#{Fleet.vehicle_label(car)} · VIN #{Fleet.vin_suffix(car)}"
    if car.account_archived_at, do: label <> "（将恢复归档）", else: label
  end

  defp access_error(:vehicle_already_bound), do: "车辆已有所属账号，请先核对并撤销原归属"
  defp access_error(:already_claimed), do: "认领码已经使用"
  defp access_error(:already_revoked), do: "认领码已经撤销"
  defp access_error(_), do: "账号或车辆状态已变化，请刷新后重试"
end
