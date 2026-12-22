defmodule TeslaMateWeb.VisibleRefresh do
  @moduledoc "One cancellable timer per visible historical report."

  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1]

  def attach(socket, callback, interval \\ 60_000) do
    socket
    |> assign(visible?: true, refresh_timer: nil, refresh_token: nil, refresh_ms: interval)
    |> attach_hook(:visible_report, :handle_info, fn
      {:refresh, token}, %{assigns: %{refresh_token: token, visible?: true}} = socket
      when is_reference(token) ->
        {:halt, socket |> refresh(callback) |> schedule()}

      {:refresh, _}, socket ->
        {:halt, socket}

      _, socket ->
        {:cont, socket}
    end)
    |> attach_hook(:report_visibility, :handle_event, fn
      "visibility", %{"visible" => visible}, socket when is_boolean(visible) ->
        socket = assign(socket, visible?: visible)
        socket = if visible, do: refresh(socket, callback), else: socket
        {:halt, schedule(socket)}

      "refresh", _, socket ->
        {:halt, socket |> refresh(callback) |> schedule()}

      _, _, socket ->
        {:cont, socket}
    end)
    |> schedule()
  end

  @doc "Pause the periodic timer for closed reports. Explicit refresh stays available."
  def automatic(socket, enabled) when is_boolean(enabled) do
    if Map.get(socket.assigns, :automatic_refresh?, true) == enabled do
      socket
    else
      socket |> assign(automatic_refresh?: enabled) |> schedule()
    end
  end

  defp refresh(socket, callback) do
    socket |> Phoenix.LiveView.clear_flash(:report_read) |> callback.()
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] ->
      Phoenix.LiveView.put_flash(socket, :report_read, "读取暂时中断，当前显示上次结果。恢复后将自动更新。")
  end

  defp schedule(socket) do
    if timer = socket.assigns.refresh_timer, do: Process.cancel_timer(timer)

    if connected?(socket) and socket.assigns.visible? and
         Map.get(socket.assigns, :automatic_refresh?, true) do
      token = make_ref()
      timer = Process.send_after(self(), {:refresh, token}, socket.assigns.refresh_ms)
      assign(socket, refresh_token: token, refresh_timer: timer)
    else
      assign(socket, refresh_token: nil, refresh_timer: nil)
    end
  end
end
