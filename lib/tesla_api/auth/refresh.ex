defmodule TeslaApi.Auth.Refresh do
  import TeslaApi.Auth, only: [post: 2]

  alias TeslaApi.{Auth, Error}

  @web_client_id TeslaApi.Auth.web_client_id()

  def refresh(%Auth{} = auth) do
    issuer_url = Auth.issuer_url(auth) |> String.trim_trailing("/")

    data = %{
      grant_type: "refresh_token",
      scope: "openid email offline_access",
      client_id: System.get_env("TESLA_AUTH_CLIENT_ID", @web_client_id),
      refresh_token: auth.refresh_token
    }

    case post("#{issuer_url}/token", data) do
      {:ok,
       %Tesla.Env{status: 200, body: %{"access_token" => access, "expires_in" => seconds} = body}}
      when is_binary(access) and byte_size(access) > 0 and is_number(seconds) and seconds >= 1 ->
        # Some providers retain the original refresh token on a successful
        # rotation. An incomplete response must not overwrite stored tokens.
        refresh = body["refresh_token"] || auth.refresh_token

        if is_binary(refresh) and byte_size(refresh) > 0 do
          auth = %Auth{
            token: body["access_token"],
            type: body["token_type"],
            expires_in: body["expires_in"],
            refresh_token: refresh,
            created_at: body["created_at"]
          }

          {:ok, auth}
        else
          {:error, %Error{reason: :token_refresh}}
        end

      {:ok, %Tesla.Env{status: 200}} ->
        {:error, %Error{reason: :token_refresh}}

      error ->
        Error.into(error, :token_refresh)
    end
  end
end
