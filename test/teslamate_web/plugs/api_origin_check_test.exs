defmodule TeslaMateWeb.Plugs.ApiOriginCheckTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import Plug.Conn
  import Plug.Test

  alias TeslaMateWeb.Plugs.ApiOriginCheck

  setup do
    previous = System.get_env("TESLAMATE_API_ORIGIN_CHECK")
    System.put_env("TESLAMATE_API_ORIGIN_CHECK", "true")

    on_exit(fn ->
      if previous do
        System.put_env("TESLAMATE_API_ORIGIN_CHECK", previous)
      else
        System.delete_env("TESLAMATE_API_ORIGIN_CHECK")
      end
    end)
  end

  test "rejects a cross-origin mutation without a referer" do
    conn =
      conn(:post, "/api/car/1/logging/resume")
      |> Map.put(:host, "teslamate.example")
      |> put_req_header("origin", "https://attacker.example")

    log =
      capture_log(fn ->
        conn = ApiOriginCheck.call(conn, [])

        assert conn.halted
        assert conn.status == 403
        assert conn.resp_body == ~s({"error":"forbidden_origin"})
      end)

    assert log =~ "[api-origin] rejected POST request"
    refute log =~ "attacker.example"
    refute log =~ "/api/car"
    refute log =~ "referer="
  end

  test "checks scheme, host and effective port, with referer only when Origin is absent" do
    req = conn(:put, "https://dash.example:7443/api/car/1/logging/resume")
    good = "https://dash.example:7443"

    for {key, url} <- [{"origin", good}, {"referer", good <> "/dashboard?car=1"}] do
      refute (req |> put_req_header(key, url) |> ApiOriginCheck.call([])).halted
    end

    capture_log(fn ->
      assert ApiOriginCheck.call(req, []).halted

      for origin <- [
            "null",
            "",
            "https://dash.example",
            "http://dash.example:7443",
            good <> "/not-an-origin",
            good <> "?q=private",
            "https://user@dash.example:7443",
            "https://other.example:7443"
          ] do
        checked =
          req
          |> put_req_header("origin", origin)
          |> put_req_header("referer", good <> "/home")
          |> ApiOriginCheck.call([])

        assert checked.halted
      end

      for headers <- [
            [{"origin", good}, {"origin", good}],
            [{"referer", good}, {"referer", good}],
            [{"origin", good}, {"sec-fetch-site", "cross-site"}]
          ] do
        assert ApiOriginCheck.call(%{req | req_headers: headers}, []).halted
      end
    end)
  end

  test "uses only explicit HTTPS origins behind a proxy and omits request content from logs" do
    old = Application.fetch_env!(:teslamate, TeslaMateWeb.Endpoint)
    on_exit(fn -> Application.put_env(:teslamate, TeslaMateWeb.Endpoint, old) end)

    config =
      Keyword.put(old, :check_origin, ["https://site.example", "https://secondary.example:4443"])

    Application.put_env(:teslamate, TeslaMateWeb.Endpoint, config)
    conn = conn(:put, "http://localhost:3000/api/car/1/logging/suspend")

    assert TeslaMateWeb.WebOrigin.socket_sources(conn) ==
             " wss://site.example wss://secondary.example:4443"

    refute (conn
            |> put_req_header("origin", "https://site.example:443")
            |> ApiOriginCheck.call([])).halted

    log =
      capture_log(fn ->
        rejected =
          conn
          |> put_req_header("origin", "http://localhost:3000")
          |> put_req_header("x-forwarded-host", "localhost")
          |> put_req_header("referer", "https://site.example/path?code=private-code")
          |> ApiOriginCheck.call([])

        assert rejected.status == 403
      end)

    refute log =~ "private-code"
    refute log =~ "localhost"
  end
end
