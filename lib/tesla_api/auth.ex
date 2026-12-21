defmodule TeslaApi.Auth do
  @web_client_id "ownerapi"
  @redirect_uri "https://auth.tesla.com/void/callback"

  def web_client_id, do: @web_client_id
  def redirect_uri, do: @redirect_uri

  @default_headers [
    {"user-agent", "TeslaMate/#{Mix.Project.config()[:version]}"},
    {"Accept", "text/html,application/xhtml+xml,application/xml;q=0.9,image/webp,*/*;q=0.8"},
    {"Accept-Language", "en-US,de-DE;q=0.5"}
  ]

  def client do
    Tesla.client(
      [
        # Refresh requests contain credentials. Never replay one at a
        # Location supplied by the remote service.
        {Tesla.Middleware.BaseUrl, System.get_env("TESLA_AUTH_HOST", "https://auth.tesla.com")},
        {Tesla.Middleware.Headers, @default_headers},
        Tesla.Middleware.JSON,
        TeslaApi.Middleware.FleetAuth,
        {Tesla.Middleware.Logger,
         debug: false, format: &TeslaApi.format_log/3, level: &log_level/1}
      ],
      {Tesla.Adapter.Finch, name: TeslaMate.HTTP, receive_timeout: 60_000}
    )
  end

  def post(url, body) do
    Tesla.post(client(), url, body)
  end

  @derive {Inspect, except: [:token, :refresh_token]}
  defstruct [:token, :type, :expires_in, :refresh_token, :created_at]

  defdelegate refresh(auth), to: __MODULE__.Refresh

  @global_issuer "https://auth.tesla.com/oauth2/v3"
  @china_issuer "https://auth.tesla.cn/oauth2/v3"

  # An access token is an untrusted hint about the region, never an arbitrary
  # destination for a refresh token. Custom providers use TESLA_AUTH_HOST.
  def issuer_url(%__MODULE__{token: token}) do
    case System.get_env("TESLA_AUTH_HOST", "") do
      "" -> official_issuer(token)
      host -> String.trim_trailing(host, "/") <> System.get_env("TESLA_AUTH_PATH", "")
    end
  end

  defp official_issuer("cn-" <> _), do: @china_issuer

  defp official_issuer(token) when is_binary(token) do
    with [_, encoded, _] <- String.split(token, ".", parts: 3),
         {:ok, data} <- Base.url_decode64(encoded, padding: false),
         {:ok, %{"iss" => issuer}} when issuer in [@china_issuer, @china_issuer <> "/"] <-
           Jason.decode(data) do
      @china_issuer
    else
      _ -> @global_issuer
    end
  end

  defp official_issuer(_), do: @global_issuer

  def region(%__MODULE__{} = auth) do
    case URI.parse(issuer_url(auth)).host do
      host when is_binary(host) ->
        cond do
          String.ends_with?(host, ".cn") -> :chinese
          String.ends_with?(host, ".com") -> :global
          true -> :other
        end

      _ ->
        :other
    end
  end

  defp log_level({:ok, %Tesla.Env{} = env}) when env.status >= 400, do: :error
  defp log_level({:ok, %Tesla.Env{}}), do: :info
  defp log_level({:error, _reason}), do: :error
end
