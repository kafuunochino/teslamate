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
        {:halt, socket |> callback.() |> schedule()}

      {:refresh, _}, socket ->
        {:halt, socket}

      _, socket ->
        {:cont, socket}
    end)
    |> attach_hook(:report_visibility, :handle_event, fn
      "visibility", %{"visible" => visible}, socket when is_boolean(visible) ->
        socket = assign(socket, visible?: visible)
        socket = if visible, do: callback.(socket), else: socket
        {:halt, schedule(socket)}

      "refresh", _, socket ->
        {:halt, socket |> callback.() |> schedule()}

      _, _, socket ->
        {:cont, socket}
    end)
    |> schedule()
  end

  defp schedule(socket) do
    if timer = socket.assigns.refresh_timer, do: Process.cancel_timer(timer)

    if connected?(socket) and socket.assigns.visible? do
      token = make_ref()
      timer = Process.send_after(self(), {:refresh, token}, socket.assigns.refresh_ms)
      assign(socket, refresh_token: token, refresh_timer: timer)
    else
      assign(socket, refresh_token: nil, refresh_timer: nil)
    end
  end
end
