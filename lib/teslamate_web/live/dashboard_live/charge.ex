defmodule TeslaMateWeb.DashboardLive.Charge do
  use TeslaMateWeb, :live_view

  alias TeslaMate.{Accounts, Fleet}
  alias TeslaMateWeb.{HistoryComponents, SampleChart, VisibleRefresh}

  @impl true
  def mount(%{"id" => id} = params, _session, socket) do
    socket =
      socket
      |> assign(
        page_title: "充电详情",
        metric: nil,
        session_id: id,
        params: Map.take(params, ~w(days page kind))
      )
      |> VisibleRefresh.attach(&refresh/1, 30_000)
      |> refresh()

    {:ok, socket}
  end

  @impl true
  def handle_event("metric", %{"key" => key}, socket) do
    if Accounts.can_access_car?(socket.assigns.current_user, socket.assigns.session.car_id) do
      {:noreply, assign(socket, metric: key)}
    else
      {:noreply, redirect(socket, to: ~p"/charging")}
    end
  end

  defp refresh(socket) do
    %{current_user: user, session_id: id, params: params} = socket.assigns

    case Fleet.charge(user, id) do
      nil ->
        socket |> put_flash(:error, "充电记录不存在或你没有访问权限") |> redirect(to: ~p"/charging")

      %{session: session, samples: samples} ->
        peak =
          samples
          |> Enum.map(& &1.charger_power)
          |> Enum.reject(&is_nil/1)
          |> Enum.max(fn -> nil end)

        charger =
          for key <- [:fast_charger_brand, :fast_charger_type, :conn_charge_cable],
              text = Enum.find_value(samples, &known(Map.get(&1, key))),
              do: text

        assign(socket,
          session: session,
          sample_count: length(samples),
          series: SampleChart.build(:charge, samples),
          peak: peak,
          heater: Enum.any?(samples, & &1.battery_heater_on),
          charger: charger |> Enum.uniq() |> Enum.join(" · "),
          back_to_charging:
            HistoryComponents.list_path(
              :charging,
              session.car_id,
              params["days"] || 90,
              params["kind"],
              params["page"] || 1
            )
        )
    end
  end

  defp known(value) when value in [nil, "", "<invalid>", "Unknown", "unknown", "<unknown>"],
    do: nil

  defp known(value), do: value
end
