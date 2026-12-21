defmodule TeslaMateWeb.SignInLive.Index do
  use TeslaMateWeb, :live_view

  import Core.Dependency, only: [call: 3]
  alias TeslaMate.{Auth, Api, Import}
  alias TeslaMate.Auth.LoginAudit
  alias TeslaMateWeb.Plugs.LoginRateLimit

  on_mount {TeslaMateWeb.InitAssigns, :locale}

  @impl true
  def mount(_params, session, socket) do
    {:ok,
     assign(socket,
       api: get_api(socket),
       page_title: "兼容采集器连接",
       error: nil,
       busy?: false,
       connected: Api.signed_in?(),
       importing: Import.enabled?(),
       client_ip: session["client_ip"] || "unknown",
       changeset: Auth.change_tokens(),
       proxy?: not is_nil(TeslaApi.Middleware.FleetAuth.token())
     )}
  end

  @impl true
  def handle_event(_, _, %{assigns: %{busy?: true}} = socket), do: {:noreply, socket}

  def handle_event("validate", %{"tokens" => params}, socket) when is_map(params) do
    {:noreply, assign(socket, changeset: Auth.change_tokens(params), error: nil)}
  end

  def handle_event("sign_in", params, socket) do
    %{client_ip: ip, api: api, proxy?: proxy?} = socket.assigns

    # The submitted values take precedence over any preceding change event.
    changeset =
      case params["tokens"] do
        values when is_map(values) and not proxy? -> Auth.change_tokens(values)
        _ when proxy? -> Auth.change_tokens()
        _ -> socket.assigns.changeset
      end

    cond do
      Import.enabled?() ->
        {:noreply, assign(socket, importing: true)}

      Api.signed_in?() ->
        {:noreply, assign(socket, connected: true)}

      not proxy? and not changeset.valid? ->
        {:noreply, assign(socket, changeset: changeset, error: "请同时填写访问令牌和刷新令牌。")}

      true ->
        case LoginRateLimit.check(ip, nil) do
          {:error, :rate_limited, retry_after} ->
            LoginAudit.record(%{ip: ip, email: nil, outcome: :blocked, reason: "rate-limit"})

            {:noreply,
             assign(socket,
               error: gettext("Too many failed attempts. Try again in %{n}s.", n: retry_after)
             )}

          :ok ->
            tokens = Ecto.Changeset.apply_changes(changeset)

            {:noreply,
             socket
             |> assign(busy?: true, error: nil, changeset: Auth.change_tokens())
             |> start_async(:authorize, fn -> call(api, :sign_in, [tokens]) end)}
        end
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:authorize, {:ok, :ok}, socket) do
    LoginAudit.record(%{ip: socket.assigns.client_ip, email: nil, outcome: :success})

    {:noreply,
     socket
     |> put_flash(:success, gettext("Signed in successfully"))
     |> redirect(to: ~p"/dashboard")}
  end

  def handle_async(:authorize, {:ok, {:error, :already_signed_in}}, socket),
    do: {:noreply, assign(socket, connected: true, busy?: false)}

  def handle_async(:authorize, result, socket) do
    ip = socket.assigns.client_ip

    {category, message} =
      case result do
        {:ok, {:error, %TeslaApi.Error{reason: reason}}}
        when reason in [:token_refresh, :unauthorized] ->
          {:token_refresh, gettext("Tokens are invalid")}

        {:ok, {:error, %TeslaApi.Error{reason: :account_locked}}} ->
          {:account_locked,
           gettext(
             "Your Tesla account is locked due to too many failed sign in attempts. To unlock your account, reset your password"
           )}

        _ ->
          {:connection_failed, "无法连接认证服务。请确认服务配置和网络连接后重试。"}
      end

    LoginAudit.record(%{ip: ip, email: nil, outcome: :failure, reason: category})
    LoginRateLimit.record_failure(ip, nil)
    {:noreply, assign(socket, error: message, busy?: false)}
  end

  if Mix.env() == :test do
    defp get_api(socket), do: (get_connect_params(socket) || %{})[:api] || Api
  else
    defp get_api(_socket), do: Api
  end
end
