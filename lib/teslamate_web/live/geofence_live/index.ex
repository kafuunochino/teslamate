defmodule TeslaMateWeb.GeoFenceLive.Index do
  use TeslaMateWeb, :live_view

  alias TeslaMate.{Locations, Settings}
  alias Settings.GlobalSettings

  alias TeslaMate.Convert

  on_mount {TeslaMateWeb.InitAssigns, :locale}

  @impl true
  def mount(_params, %{"settings" => settings}, socket) do
    unit_of_length =
      case settings do
        %GlobalSettings{unit_of_length: :km} -> :m
        %GlobalSettings{unit_of_length: :mi} -> :ft
      end

    assigns = %{
      search: "",
      path:
        if(socket.assigns.live_action == :admin, do: "/admin/geo-fences", else: "/geo-fences"),
      unit_of_length: unit_of_length,
      page_title: gettext("Geo-Fences")
    }

    {:ok, socket |> assign(assigns) |> load()}
  end

  @impl true
  def handle_event("filter", %{"q" => search}, socket) when is_binary(search) do
    {:noreply, assign(socket, search: String.slice(search, 0, 255))}
  end

  def handle_event("delete", %{"id" => id}, socket) do
    case Locations.delete_geofence(socket.assigns.current_user, id) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:success, "围栏已删除，原有充电费用保留") |> load()}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "围栏不存在或无权操作")}
    end
  end

  defp load(socket) do
    user = socket.assigns.current_user
    fences = Locations.list_geofences(user)
    usage = if fences == [], do: %{}, else: Locations.geofence_charging(user)
    assign(socket, geofences: fences, usage: usage)
  end

  defp filter(fences, search) do
    term = String.downcase(String.trim(search))
    Enum.filter(fences, &String.contains?(String.downcase(&1.name), term))
  end

  defp priced?(fence), do: !is_nil(fence.cost_per_unit) or !is_nil(fence.session_fee)

  defp rate(fence) do
    unit = if fence.billing_type == :per_minute, do: "分钟", else: "kWh"

    [
      if(fence.cost_per_unit,
        do: "¥#{Decimal.to_string(Decimal.normalize(fence.cost_per_unit), :normal)}/#{unit}"
      ),
      if(fence.session_fee, do: "#{money(fence.session_fee)}/次")
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" + ")
  end
end
