defmodule TeslaMateWeb.DashboardLive.Charging do
  use TeslaMateWeb, :live_view

  alias TeslaMate.{ChargeCosts, Fleet}
  alias TeslaMate.Log.ChargingProcess
  alias TeslaMateWeb.{BatteryRefresh, HistoryComponents}
  import TeslaMateWeb.BatteryComponents, only: [battery_panel: 1]

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "充电",
       restore_editor: get_connect_params(socket)["editing_charge"],
       report: nil,
       editing_charge: nil,
       cost_changeset: nil,
       cost_notice: nil
     )
     |> BatteryRefresh.attach(:charging)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    report =
      Fleet.charging(
        socket.assigns.current_user,
        params["car"],
        params["days"] || 90,
        params["page"],
        params["kind"]
      )

    restore = socket.assigns.restore_editor

    socket =
      socket
      |> assign(editing_charge: nil, cost_changeset: nil, cost_notice: nil, restore_editor: nil)
      |> BatteryRefresh.loaded(report)

    # Reconnect only. The row must still belong to this page and vehicle.
    if is_binary(restore) and byte_size(restore) <= 12,
      do: open_editor(socket, restore),
      else: {:noreply, socket}
  end

  @impl true
  def handle_event("select_vehicle", %{"vehicle" => %{"id" => id}}, socket) do
    report = socket.assigns.report

    {:noreply,
     push_patch(socket, to: HistoryComponents.list_path(:charging, id, report.days, report.kind))}
  end

  def handle_event("select_range", %{"days" => days}, socket) do
    report = socket.assigns.report

    {:noreply,
     push_patch(socket,
       to: HistoryComponents.list_path(:charging, report.car && report.car.id, days, report.kind)
     )}
  end

  def handle_event("select_kind", %{"kind" => kind}, socket) do
    report = socket.assigns.report

    {:noreply,
     push_patch(socket,
       to: HistoryComponents.list_path(:charging, report.car && report.car.id, report.days, kind)
     )}
  end

  def handle_event("edit_cost", %{"id" => id}, socket), do: open_editor(socket, id)

  def handle_event(
        "recover_cost",
        %{"bill_base" => base} = params,
        %{assigns: %{editing_charge: %ChargingProcess{} = charge}} = socket
      ) do
    if ChargeCosts.draft_base(charge) == base,
      do: handle_event("validate_cost", params, socket),
      else: {:noreply, cost_error(socket, "断线期间账单已变化，请重新核对最新费用。")}
  end

  def handle_event("recover_cost", _, socket), do: {:noreply, socket}

  def handle_event(
        "validate_cost",
        %{"charge_cost" => params},
        %{assigns: %{editing_charge: %ChargingProcess{} = charge}} = socket
      )
      when is_map(params) do
    case ChargeCosts.get(socket.assigns.current_user, charge.id) do
      %ChargingProcess{end_date: end_date} when not is_nil(end_date) ->
        changeset = charge |> ChargeCosts.change(params) |> Map.put(:action, :validate)
        {:noreply, assign(socket, cost_changeset: changeset)}

      _ ->
        {:noreply, cost_error(socket, "记录不存在或你已没有修改权限。")}
    end
  end

  def handle_event("validate_cost", _params, socket), do: {:noreply, socket}

  def handle_event("cancel_cost", _params, socket) do
    {:noreply, assign(socket, editing_charge: nil, cost_changeset: nil, cost_notice: nil)}
  end

  def handle_event(
        "save_cost",
        %{"charge_cost" => params},
        %{assigns: %{editing_charge: %ChargingProcess{} = charge}} = socket
      )
      when is_map(params) do
    case ChargeCosts.update(socket.assigns.current_user, charge, params) do
      {:ok, updated} ->
        message =
          if is_nil(updated.cost),
            do: "费用已清空，记录标记为未填写。",
            else: "费用已保存，统计已更新。"

        {:noreply,
         socket
         |> BatteryRefresh.reload()
         |> assign(
           editing_charge: nil,
           cost_changeset: nil,
           cost_notice: %{error: false, message: message}
         )}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, cost_changeset: changeset)}

      {:error, :conflict} ->
        {:noreply, cost_error(socket, "费用已被更新，请重新打开编辑后确认。")}

      {:error, :in_progress} ->
        {:noreply, cost_error(socket, "充电结束后可填写实际费用。")}

      {:error, :forbidden} ->
        {:noreply, cost_error(socket, "记录不存在或你已没有修改权限。")}
    end
  end

  def handle_event("save_cost", _params, socket) do
    {:noreply, cost_error(socket, "请先选择要修改的充电记录。")}
  end

  defp open_editor(socket, id) do
    selected =
      Enum.find(get_in(socket.assigns, [:report, :sessions]) || [], &(to_string(&1.id) == id))

    charge = selected && ChargeCosts.get(socket.assigns.current_user, selected.id)

    case charge do
      %ChargingProcess{end_date: end_date} when not is_nil(end_date) ->
        {:noreply,
         assign(socket,
           editing_charge: charge,
           cost_changeset: ChargeCosts.change(charge),
           cost_notice: nil
         )}

      %ChargingProcess{} ->
        {:noreply, cost_error(socket, "充电结束后可填写实际费用。")}

      _ ->
        {:noreply, cost_error(socket, "记录不存在或你已没有修改权限。")}
    end
  end

  defp cost_error(socket, message) do
    socket
    |> BatteryRefresh.reload()
    |> assign(
      editing_charge: nil,
      cost_changeset: nil,
      cost_notice: %{error: true, message: message}
    )
  end
end
