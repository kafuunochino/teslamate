defmodule TeslaMateWeb.DashboardLive.Signals do
  use TeslaMateWeb, :live_view
  alias TeslaMate.Fleet
  alias TeslaMate.TeslaFleet.Signals
  @impl true
  def mount(_, _, socket) do
    {:ok,
     socket
     |> assign(
       page_title: "车辆信号",
       search: "",
       group: "",
       filter: "received",
       groups: Signals.groups()
     )
     |> TeslaMateWeb.VisibleRefresh.attach(&load/1, 5000)}
  end

  @impl true
  def handle_params(params, _, socket) do
    {:noreply, socket |> assign(car_id: params["car"]) |> load()}
  end

  @impl true
  def handle_event("select_vehicle", %{"vehicle" => %{"id" => id}}, socket),
    do: {:noreply, push_patch(socket, to: ~p"/signals?car=#{id}")}

  def handle_event("search", %{"q" => q, "group" => g, "filter" => f}, socket)
      when is_binary(q) and is_binary(g) and f in ~w(received fresh invalid all),
      do: {:noreply, assign(socket, search: String.slice(q, 0, 72), group: g, filter: f)}

  def handle_event("clear", _, socket),
    do: {:noreply, assign(socket, search: "", group: "", filter: "received")}

  defp load(socket) do
    {cars, car} = Fleet.resolve_vehicle(socket.assigns.current_user, socket.assigns.car_id)
    data = if car, do: Signals.for_car(car), else: []

    assign(socket,
      cars: cars,
      car: car,
      car_id: car && car.id,
      data: data,
      received: Enum.count(data, &(&1.status != :missing)),
      fresh: Enum.count(data, &(&1.status == :fresh)),
      invalid: Enum.count(data, &(&1.status == :invalid))
    )
  end

  defp matches(data, filter, group, search) do
    query = search |> String.trim() |> String.downcase()

    data
    |> Enum.filter(fn s ->
      (group == "" or s.group == group) and
        (filter == "all" or (filter == "received" and s.status != :missing) or
           to_string(s.status) == filter) and
        String.contains?(String.downcase(s.label <> " " <> s.key), query)
    end)
    |> Enum.group_by(& &1.group)
  end

  defp status(:fresh), do: "近 2 分钟"
  defp status(:last), do: "最近记录"
  defp status(:invalid), do: "暂无有效值"
  defp status(:missing), do: "未上报"
end
