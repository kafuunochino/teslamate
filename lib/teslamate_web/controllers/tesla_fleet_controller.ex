defmodule TeslaMateWeb.TeslaFleetController do
  use TeslaMateWeb, :controller
  alias TeslaMate.{Accounts, TeslaFleet}
  alias TeslaMate.TeslaFleet.{Config, Readings, Scopes}
  @cookie "_teslamate_fleet_oauth"
  @secure_cookie Mix.env() == :prod
  @page "/tesla-account"

  def index(conn, _params), do: render_page(conn)

  def start(conn, params) do
    token = conn.assigns.current_user_session_token

    options =
      if conn.method == "POST", do: Map.get(params, "scopes", []), else: ["vehicle_location"]

    case TeslaFleet.start_authorization(token, options) do
      {:ok, url, state} ->
        cookie =
          Jason.encode!(%{"state" => state, "token" => Base.url_encode64(token, padding: false)})

        conn
        |> put_resp_cookie(@cookie, cookie,
          encrypt: true,
          secure: conn.scheme == :https or @secure_cookie,
          http_only: true,
          same_site: "Lax",
          max_age: 600,
          path: "/auth/tesla"
        )
        |> put_resp_header("cache-control", "no-store")
        |> put_resp_header("referrer-policy", "no-referrer")
        |> open_authorization(url)

      {:error, reason} ->
        failure(conn, reason)
    end
  end

  # Chromium enforces form-action 'self' across the entire POST redirect
  # chain. Finish that form locally before navigating to the configured Tesla
  # login origin. No scopes or redirect targets come from a client-side URL.
  defp open_authorization(%{method: "POST"} = conn, url) do
    conn
    |> put_root_layout(false)
    |> put_layout(false)
    |> render("authorize.html", authorization_url: url)
  end

  defp open_authorization(conn, url), do: redirect(conn, external: url)

  def callback(conn, params) do
    conn = fetch_cookies(conn, encrypted: [@cookie])
    cookie = conn.cookies[@cookie]

    conn =
      conn
      |> delete_resp_cookie(@cookie, path: "/auth/tesla")
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("referrer-policy", "no-referrer")

    with {:ok, %{"state" => expected, "token" => encoded}} <- Jason.decode(cookie || ""),
         {:ok, token} <- Base.url_decode64(encoded, padding: false),
         {:ok, user} <- TeslaFleet.consume_state(params["state"], expected, token),
         code when is_binary(code) <- params["code"],
         {:ok, _} <- TeslaFleet.connect(code, user, token) do
      if Accounts.get_user_by_session_token(token) do
        conn
        |> put_session(:user_session_token, token)
        |> put_session(:live_socket_id, Accounts.live_socket_id(token))
        |> assign(:current_user, user)
        |> assign(:current_user_session_token, token)
        |> assign(:tesla_fleet_completed, true)
        |> put_flash(:info, "Tesla 官网授权成功，车辆已关联到当前账号")
        |> render("completed.html", page_title: "Tesla 授权成功")
      else
        conn |> put_flash(:info, "车辆授权已更新，请重新登录") |> redirect(to: "/sign_in")
      end
    else
      {:error, reason} -> failure(conn, reason)
      _ -> failure(conn, :invalid_state)
    end
  end

  def check(conn, %{"vin" => vin}) do
    render_result(
      conn,
      TeslaFleet.check_vehicle(
        conn.assigns.current_user,
        vin,
        conn.assigns.current_user_session_token
      )
    )
  end

  def check(conn, _), do: failure(conn, :unknown_vehicle)

  def configure(conn, %{"vin" => vin, "interval" => interval} = params)
      when is_binary(interval) and byte_size(interval) <= 3 do
    result =
      case Integer.parse(interval) do
        {seconds, ""} when seconds in [5, 10, 30, 60, 300] ->
          TeslaFleet.configure_vehicle(
            conn.assigns.current_user,
            vin,
            seconds,
            params["groups"] || [],
            conn.assigns.current_user_session_token
          )

        _ ->
          {:error, :invalid_interval}
      end

    render_result(conn, result)
  end

  def configure(conn, _), do: failure(conn, :unknown_vehicle)

  def disconnect(conn, _) do
    case TeslaFleet.disconnect(conn.assigns.current_user) do
      {:ok, :ok} ->
        conn
        |> put_flash(:info, "本账号的 Tesla 授权已解除，历史车辆数据已保留，请重新登录")
        |> TeslaMateWeb.UserAuth.log_out_user()

      {:error, reason} ->
        failure(conn, reason)
    end
  end

  def invoice(conn, params) do
    case TeslaMate.TeslaFleet.Invoice.fetch(
           conn.assigns.current_user,
           conn.assigns.current_user_session_token,
           params["ticket"]
         ) do
      {:ok, pdf} ->
        conn
        |> put_resp_header("cache-control", "private, no-store")
        |> put_resp_header("x-content-type-options", "nosniff")
        |> send_download({:binary, pdf},
          filename: "tesla-invoice.pdf",
          content_type: "application/pdf"
        )

      _ ->
        conn |> put_flash(:error, "发票凭证已失效，请重新查询账单") |> redirect(to: "/controls?group=bills")
    end
  end

  def public_key(conn, _) do
    with {:ok, c} <- Config.get(),
         path when is_binary(path) <- c["public_key_file"],
         {:ok, pem} <- read_public_key(path) do
      conn
      |> put_resp_content_type("application/x-pem-file")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("cache-control", "public, max-age=300")
      |> send_resp(200, pem)
    else
      _ -> send_resp(conn, 404, "Not found")
    end
  end

  # Serve just the validated public entry. A misconfigured bundle must
  # never expose the rest of the file through this unauthenticated route.
  defp read_public_key(path) do
    with {:ok, %File.Stat{type: :regular, size: n}} when n in 1..4096 <- File.stat(path),
         {:ok, pem} when byte_size(pem) <= 4096 <- File.read(path),
         [{:SubjectPublicKeyInfo, _, :not_encrypted} = entry] <- :public_key.pem_decode(pem),
         _key <- :public_key.pem_entry_decode(entry),
         canonical = String.trim(:public_key.pem_encode([entry])),
         true <- String.trim(pem) == canonical do
      {:ok, canonical <> "\n"}
    else
      _ -> :invalid
    end
  rescue
    _ -> :invalid
  end

  defp render_page(conn) do
    c =
      case Config.get() do
        {:ok, c} -> c
        _ -> %{}
      end

    overview = TeslaFleet.connection_overview(conn.assigns.current_user)
    %{connected: connected, cars: cars} = overview

    authorized =
      connected and is_nil(overview.reconnect_at) and
        DateTime.after?(overview.expires_at, DateTime.utc_now())

    reception = Readings.reception(Enum.map(cars, & &1.id))
    domain = c["domain"] || URI.parse(c["origin"] || "").host

    pairing_origin =
      if c["region"] == "cn", do: "https://www.tesla.cn", else: "https://www.tesla.com"

    conn
    |> put_resp_header("cache-control", "no-store")
    |> render("index.html",
      page_title: "Tesla 连接",
      configured: c != %{},
      connected: connected,
      authorized: authorized,
      reconnect: not is_nil(overview.reconnect_at),
      expires_at: overview.expires_at,
      scope_choices: Scopes.choices(),
      saved_scopes: overview.scopes,
      cars: cars,
      reception: reception,
      pairing_url:
        if(is_binary(domain) and domain != "",
          do: pairing_origin <> "/_ak/" <> URI.encode_www_form(domain)
        ),
      interval: 10
    )
  end

  defp render_result(conn, {:error, reason}), do: failure(conn, reason)

  # Redirect after a manual check/configuration so browser reloads only read
  # local state. Keep raw responses, tokens and VINs out of the flash cookie.
  defp render_result(conn, {:ok, result}) do
    conn
    |> put_flash(:info, TeslaMateWeb.TeslaFleetView.status_summary(result))
    |> redirect(to: @page)
  end

  defp failure(conn, reason),
    do: conn |> put_flash(:error, TeslaFleet.error_message(reason)) |> redirect(to: @page)
end
