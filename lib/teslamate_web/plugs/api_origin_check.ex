defmodule TeslaMateWeb.Plugs.ApiOriginCheck do
  @moduledoc """
  Require a unique, exact same-origin browser source for API mutations.
  An absent Origin may fall back to Referer. An invalid one never does.
  Authentication, authorization and CSRF protection remain independent.
  """
  import Plug.Conn
  require Logger
  alias TeslaMateWeb.{Config, WebOrigin}

  def init(opts), do: opts

  def call(conn, _opts) do
    if Config.api_origin_check?() and conn.method in ~w(POST PUT PATCH DELETE) and
         not same_origin?(conn) do
      # Referrers, paths and arbitrary request headers can contain secrets.
      Logger.warning("[api-origin] rejected #{conn.method} request")

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(403, ~s({"error":"forbidden_origin"}))
      |> halt()
    else
      conn
    end
  end

  defp same_origin?(conn) do
    get_req_header(conn, "sec-fetch-site") in [[], ["same-origin"]] and
      case {get_req_header(conn, "origin"), get_req_header(conn, "referer")} do
        {[url], _} -> WebOrigin.trusted?(conn, url, :origin)
        {[], [url]} -> WebOrigin.trusted?(conn, url, :referer)
        _ -> false
      end
  end
end
