defmodule TeslaMateWeb.WebOrigin do
  @moduledoc """
  Exact browser origins for reverse-proxied and direct installations.
  Never infer permission from a forwarded host or scheme header.
  """
  @host ~r/\A(?:[a-z0-9._-]+|[0-9a-f:]+)\z/i

  def trusted?(conn, url, type) do
    with {:ok, origin} <- parse(url, type), do: origin in allowed(conn)
  end

  # Some browsers require an explicit websocket source in addition to 'self'.
  def socket_sources(conn) do
    for {scheme, host, port} <- allowed(conn), into: "" do
      protocol = if scheme == "https", do: "wss", else: "ws"
      authority = if String.contains?(host, ":"), do: "[#{host}]", else: host
      suffix = if port == URI.default_port(scheme), do: "", else: ":#{port}"
      " #{protocol}://#{authority}#{suffix}"
    end
  end

  defp allowed(conn) do
    case Application.get_env(:teslamate, TeslaMateWeb.Endpoint)[:check_origin] do
      list when is_list(list) ->
        for url when is_binary(url) <- list,
            {:ok, origin} <- [parse(String.trim(url), :origin)],
            uniq: true,
            do: origin

      _ ->
        case canonical(to_string(conn.scheme), conn.host, conn.port) do
          {:ok, origin} -> [origin]
          _ -> []
        end
    end
  end

  defp parse(url, type) when is_binary(url) and byte_size(url) <= 4096 do
    with {:ok, %URI{userinfo: nil, fragment: nil} = uri} <- URI.new(url),
         true <- type == :referer or (uri.path in [nil, "", "/"] and is_nil(uri.query)) do
      canonical(uri.scheme, uri.host, uri.port)
    else
      _ -> false
    end
  end

  defp parse(_, _), do: false

  defp canonical(scheme, host, port)
       when scheme in ["http", "https"] and is_binary(host) and
              is_integer(port) and port in 1..65535 do
    if host =~ @host, do: {:ok, {scheme, String.downcase(host), port}}, else: false
  end

  defp canonical(_, _, _), do: false
end
