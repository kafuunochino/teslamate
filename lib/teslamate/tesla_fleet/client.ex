defmodule TeslaMate.TeslaFleet.Client do
  @moduledoc false
  alias TeslaMate.TeslaFleet.Config

  def exchange(code) do
    with {:ok, c} <- Config.get() do
      token(
        %{
          "grant_type" => "authorization_code",
          "client_id" => c["client_id"],
          "client_secret" => c["client_secret"],
          "code" => code,
          "audience" => c["api"],
          "redirect_uri" => c["redirect_uri"]
        },
        c
      )
    end
  end

  def refresh(refresh_token) do
    with {:ok, c} <- Config.get() do
      token(
        %{
          "grant_type" => "refresh_token",
          "client_id" => c["client_id"],
          "refresh_token" => refresh_token
        },
        c
      )
    end
  end

  def request(method, path, access, body \\ nil) do
    with {:ok, c} <- Config.get() do
      send_request(
        method,
        c["api"] <> path,
        [{"authorization", "Bearer " <> access}],
        body && Jason.encode!(body)
      )
    end
  end

  def configure(vin, access, config) do
    signed("/api/1/vehicles/fleet_telemetry_config", access, %{
      "vins" => [vin],
      "config" => config
    })
  end

  def command(vin, name, access, args) do
    signed("/api/1/vehicles/#{vin}/command/#{name}", access, args)
  end

  def proxy_ready?(config) do
    with url when is_binary(url) <- config["proxy_url"],
         %URI{scheme: "https", host: host, path: path, userinfo: nil, query: nil, fragment: nil} <-
           URI.parse(url),
         true <- path in [nil, "", "/"] and host in ["fleet-proxy", "localhost", "127.0.0.1"] do
      is_binary(config["proxy_ca_file"]) or
        is_function(Application.get_env(:teslamate, :tesla_fleet_http), 4)
    else
      _ -> false
    end
  end

  # The proxy owns the private key. The app only sends allowlisted command
  # names over pinned TLS. Do not retry a failed command via another route.
  defp signed(path, access, args) do
    with {:ok, c} <- Config.get(), true <- proxy_ready?(c) do
      send_request(
        :post,
        String.trim_trailing(c["proxy_url"], "/") <> path,
        [{"authorization", "Bearer " <> access}],
        Jason.encode!(args),
        :proxy
      )
    else
      _ -> {:error, :proxy_not_configured}
    end
  end

  def partner(scope, operation) when is_function(operation, 1) do
    with {:ok, c} <- Config.get(),
         true <- c["partner_enabled"] == true,
         {:ok, %{"access_token" => access}} when is_binary(access) <-
           token(
             %{
               "grant_type" => "client_credentials",
               "client_id" => c["client_id"],
               "client_secret" => c["client_secret"],
               "audience" => c["api"],
               "scope" => "openid " <> scope
             },
             c
           ) do
      operation.(access)
    else
      {:error, _} = error -> error
      _ -> {:error, :partner_disabled}
    end
  end

  def invoice(id, access) do
    with {:ok, c} <- Config.get() do
      send_request(
        :get,
        c["api"] <> "/api/1/dx/charging/invoice/" <> id,
        [{"authorization", "Bearer " <> access}],
        nil,
        :pdf
      )
    end
  end

  defp token(params, c) do
    send_request(
      :post,
      c["auth"] <> "/oauth2/v3/token",
      [{"content-type", "application/x-www-form-urlencoded"}],
      URI.encode_query(params)
    )
  end

  # No HTTP logger: OAuth response bodies and request headers contain credentials.
  # Keep errors to status codes; never expose response bodies to HTML or logs.
  defp send_request(method, url, headers, body, pool \\ :public) do
    case Application.get_env(:teslamate, :tesla_fleet_http) do
      fun when is_function(fun, 4) ->
        fun.(method, url, headers, body)

      _ ->
        headers = [
          {"accept", if(pool == :pdf, do: "application/pdf", else: "application/json")},
          {"user-agent", "ChinoCarData/TeslaMate"} | headers
        ]

        headers =
          if body && !List.keymember?(headers, "content-type", 0),
            do: [{"content-type", "application/json"} | headers],
            else: headers

        name = if pool == :proxy, do: TeslaMate.TeslaFleet.ProxyHTTP, else: TeslaMate.HTTP

        with {:ok, response} <-
               Finch.build(method, url, headers, body)
               |> Finch.request(name, receive_timeout: 30_000) do
          case response do
            %Finch.Response{status: 200, body: "%PDF-" <> _ = pdf}
            when pool == :pdf and byte_size(pdf) <= 12_000_000 ->
              {:ok, pdf}

            %Finch.Response{status: s, body: ""} when s in 200..299 ->
              {:ok, %{}}

            %Finch.Response{status: s, body: b}
            when s in 200..299 and byte_size(b) <= 8_000_000 ->
              case Jason.decode(b) do
                {:ok, %{} = data} -> {:ok, data}
                {:ok, data} when is_list(data) -> {:ok, %{"response" => data}}
                _ -> {:error, :invalid_response}
              end

            %Finch.Response{status: s} when s in 200..299 ->
              {:error, :invalid_response}

            %Finch.Response{status: 401} ->
              {:error, :authorization_expired}

            %Finch.Response{status: 403} ->
              {:error, :permission_denied}

            %Finch.Response{status: 429} ->
              {:error, :rate_limited}

            %Finch.Response{status: s} ->
              {:error, {:http, s}}
          end
        else
          _ -> {:error, :network_error}
        end
    end
  rescue
    _ -> {:error, :network_error}
  catch
    :exit, _ -> {:error, :network_error}
  end
end
