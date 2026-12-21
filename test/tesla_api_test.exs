defmodule TeslaApiTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import Mock
  alias TeslaApi.Auth

  describe "authentication provider" do
    setup do
      for name <- ~w(TESLA_AUTH_HOST TESLA_AUTH_PATH) do
        before = System.get_env(name)
        System.delete_env(name)

        on_exit(fn ->
          if before, do: System.put_env(name, before), else: System.delete_env(name)
        end)
      end

      :ok
    end

    test "selects a known region or uses the server-configured provider" do
      token = fn issuer ->
        payload = Jason.encode!(%{"iss" => issuer}) |> Base.url_encode64(padding: false)
        %Auth{token: "header.#{payload}.signature", refresh_token: "private-refresh"}
      end

      assert Auth.region(token.("https://auth.tesla.cn/oauth2/v3")) == :chinese
      assert Auth.region(%Auth{token: "cn-example"}) == :chinese
      auth = token.("https://unconfigured.example.com")
      assert Auth.issuer_url(auth) == "https://auth.tesla.com/oauth2/v3"
      refute inspect(auth) =~ "private-refresh"
      refute inspect(auth) =~ "signature"
      System.put_env("TESLA_AUTH_HOST", "https://provider.example.com/")
      System.put_env("TESLA_AUTH_PATH", "/auth")
      assert Auth.issuer_url(auth) == "https://provider.example.com/auth"
    end

    test "refresh requires usable credentials and keeps a non-rotated refresh token" do
      auth = %Auth{token: "access", refresh_token: "original"}

      with_mock Auth, [:passthrough],
        post: fn _, _ ->
          {:ok, %Tesla.Env{status: 200, body: %{"access_token" => "new", "expires_in" => 3600}}}
        end do
        assert {:ok, %Auth{token: "new", refresh_token: "original"}} = Auth.refresh(auth)
      end

      with_mock Auth, [:passthrough],
        post: fn _, _ -> {:ok, %Tesla.Env{status: 200, body: %{}}} end do
        assert {:error, %TeslaApi.Error{reason: :token_refresh}} = Auth.refresh(auth)
      end
    end
  end

  test "redacts token query params from request logs" do
    secret = "secret-query-token"

    log =
      %Tesla.Env{
        method: :get,
        url: "https://owner-api.teslamotors.com/api/1/vehicles/1/vehicle_data?token=#{secret}"
      }
      |> TeslaApi.format_log({:ok, %Tesla.Env{status: 408}}, 18_345)
      |> IO.iodata_to_binary()

    refute log =~ secret
    assert log =~ "redacted"
    assert log =~ "GET https://owner-api.teslamotors.com"
    assert log =~ "-> 408"
  end

  test "debug logs omit credentials, queries and raw API bodies" do
    secret = "secret-access-token"

    level = Logger.level()
    Logger.configure(level: :debug)

    log =
      try do
        capture_log(fn ->
          assert {:ok, %Tesla.Env{status: 200}} =
                   Tesla.Middleware.Logger.call(
                     %Tesla.Env{
                       method: :get,
                       url: "https://owner-api.teslamotors.com/api/1/vehicles",
                       headers: [{"Authorization", "Bearer #{secret}"}],
                       query: [token: "private-query"],
                       body: "request-body"
                     },
                     [
                       fn: fn env ->
                         {:ok, %{env | status: 200, headers: [], body: "private-response"}}
                       end
                     ],
                     tesla_api_logger_opts()
                   )
        end)
      after
        Logger.configure(level: level)
      end

    refute log =~ secret
    assert log =~ "GET https://owner-api.teslamotors.com/api/1/vehicles -> 200"
    refute log =~ "Authorization"
    refute log =~ "private-query"
    refute log =~ "request-body"
    refute log =~ "private-response"
  end

  defp tesla_api_logger_opts do
    TeslaApi.client().pre
    |> Enum.find(fn
      {Tesla.Middleware.Logger, :call, [_opts]} -> true
      _middleware -> false
    end)
    |> elem(2)
    |> List.first()
  end
end
