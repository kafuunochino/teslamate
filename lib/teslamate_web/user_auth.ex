defmodule TeslaMateWeb.UserAuth do
  @moduledoc false
  import Phoenix.Component
  import Phoenix.Controller
  import Plug.Conn, except: [assign: 3]
  alias TeslaMate.Accounts
  alias TeslaMateWeb.Router.Helpers, as: Routes
  @session_key :user_session_token
  @session_check_ms 60_000

  def fetch_current_user(conn, _opts) do
    token = get_session(conn, @session_key)
    user = Accounts.get_user_by_session_token(token)

    conn =
      conn
      |> Plug.Conn.assign(:current_user_session_token, token)
      |> Plug.Conn.assign(:current_user, user)
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("cross-origin-resource-policy", "same-origin")
      |> put_resp_header("x-robots-tag", "noindex, nofollow, noarchive")

    if user do
      Accounts.touch_session(token)
      put_session(conn, :live_socket_id, Accounts.live_socket_id(token))
    else
      conn
    end
  end

  def redirect_if_authenticated(%Plug.Conn{assigns: %{current_user: user}} = conn, _opts)
      when not is_nil(user) do
    conn |> redirect(to: Routes.dashboard_path(conn, :home)) |> halt()
  end

  def redirect_if_authenticated(conn, _opts), do: conn

  def require_authenticated_user(%Plug.Conn{assigns: %{current_user: nil}} = conn, _opts) do
    conn
    |> put_flash(:error, "请先登录后继续")
    |> redirect(to: Routes.user_session_path(conn, :new))
    |> halt()
  end

  def require_authenticated_user(conn, _opts), do: conn

  def require_admin(%Plug.Conn{assigns: %{current_user: user}} = conn, _opts) do
    if Accounts.authorized_admin?(user) do
      conn
    else
      conn
      |> TeslaMateWeb.FallbackController.not_found()
      |> halt()
    end
  end

  def session_metadata(conn) do
    ip = conn.private[:client_ip] || TeslaMateWeb.Plugs.ClientIP.resolve(conn)
    %{user_agent: get_req_header(conn, "user-agent") |> List.first(), ip_address: ip}
  end

  def log_in_user(conn, user) do
    if Accounts.Security.enabled?(user) do
      case Accounts.Security.create_challenge(user) do
        {:ok, challenge} ->
          conn
          |> configure_session(renew: true)
          |> clear_session()
          |> put_session(:login_challenge, challenge)
          |> redirect(to: "/sign_in/verify")

        _ ->
          conn |> redirect(to: "/sign_in")
      end
    else
      case Accounts.create_login_session(user, session_metadata(conn)) do
        {:ok, token} -> finish_login(conn, user, token)
        _ -> conn |> redirect(to: "/sign_in")
      end
    end
  end

  def finish_login(conn, user, token) do
    conn = put_authenticated_session(conn, token)

    conn =
      if user.deletion_scheduled_at,
        do: put_flash(conn, :success, "已取消账号注销，账号恢复正常使用"),
        else: conn

    redirect(conn, to: "/dashboard")
  end

  def put_authenticated_session(conn, token) do
    Plug.CSRFProtection.delete_csrf_token()

    conn
    |> configure_session(renew: true)
    |> clear_session()
    |> put_session(@session_key, token)
    |> put_session(:live_socket_id, Accounts.live_socket_id(token))
  end

  def log_out_user(conn) do
    Accounts.delete_session(get_session(conn, @session_key))
    conn |> configure_session(drop: true) |> redirect(to: Routes.user_session_path(conn, :new))
  end

  def on_mount(:mount_current_user, _params, session, socket),
    do: {:cont, mount_user(socket, session)}

  def on_mount(requirement, _params, session, socket)
      when requirement in [:ensure_authenticated, :ensure_admin] do
    socket = mount_user(socket, session)

    if permitted?(socket.assigns.current_user, requirement) do
      if Phoenix.LiveView.connected?(socket),
        do: Process.send_after(self(), :check_account_session, @session_check_ms)

      {:cont, attach_rechecks(socket, requirement)}
    else
      {:halt, reject_socket(socket)}
    end
  end

  defp mount_user(socket, session) do
    token = Map.get(session, Atom.to_string(@session_key))

    socket
    |> assign(:current_user, Accounts.get_user_by_session_token(token))
    |> assign(:current_user_session_token, token)
  end

  defp attach_rechecks(socket, requirement) do
    socket
    |> Phoenix.LiveView.attach_hook(:session_events, :handle_event, fn _, _, socket ->
      recheck(socket, requirement)
    end)
    |> attach_navigation_recheck(requirement)
    |> Phoenix.LiveView.attach_hook(:session_messages, :handle_info, fn message, socket ->
      recheck(socket, requirement, message)
    end)
  end

  defp attach_navigation_recheck(socket, requirement) do
    if socket.view in [TeslaMateWeb.CarLive.Index, TeslaMateWeb.CarLive.Summary] do
      socket
    else
      Phoenix.LiveView.attach_hook(socket, :session_navigation, :handle_params, fn _, _, socket ->
        recheck(socket, requirement, :navigation)
      end)
    end
  end

  defp recheck(socket, requirement, context \\ :event) do
    token = socket.assigns.current_user_session_token
    user = Accounts.get_user_by_session_token(token)

    if permitted?(user, requirement) do
      socket =
        socket |> Phoenix.LiveView.clear_flash(:session_check) |> assign(:current_user, user)

      # Validate every event. Only the periodic heartbeat needs to write
      # last_seen_at, regardless of the telemetry or UI refresh frequency.
      if context == :check_account_session do
        :ok = Accounts.touch_session(token)
        Process.send_after(self(), :check_account_session, @session_check_ms)
        {:halt, socket}
      else
        {:cont, socket}
      end
    else
      {:halt, reject_socket(socket)}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] ->
      # Do not replay form submissions or consume data before permissions
      # can be checked. A missed timer would otherwise stop updates forever.
      if context == :navigation do
        {:halt, reject_socket(socket)}
      else
        retry_timer(context, socket.assigns)
        {:halt, Phoenix.LiveView.put_flash(socket, :session_check, "暂时无法验证登录状态，本次操作未执行。请稍后重试。")}
      end
  end

  defp retry_timer(:check_account_session, _),
    do: Process.send_after(self(), :check_account_session, 10_000)

  defp retry_timer({:refresh, key} = message, %{refresh_token: key}) when is_reference(key),
    do: Process.send_after(self(), message, 5_000)

  defp retry_timer({:battery_refresh, key} = message, %{battery_token: key})
       when is_reference(key),
       do: Process.send_after(self(), message, 5_000)

  defp retry_timer(_, _), do: :ok

  defp permitted?(nil, _), do: false
  # The user here always comes from the fresh database session query.
  defp permitted?(user, :ensure_admin), do: Accounts.admin?(user)
  defp permitted?(_user, :ensure_authenticated), do: true

  defp reject_socket(socket) do
    socket
    |> Phoenix.LiveView.put_flash(:error, "登录或权限已失效，请重新登录")
    |> Phoenix.LiveView.redirect(to: "/sign_in")
  end
end
