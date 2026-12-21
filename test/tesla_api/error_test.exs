defmodule TeslaApi.ErrorTest do
  use ExUnit.Case, async: true

  alias TeslaApi.Error

  test "redacts access tokens when inspected" do
    secret = "secret-access-token"

    {:error, error} =
      Error.into(
        {:ok,
         %Tesla.Env{
           method: :get,
           url: "https://owner-api.teslamotors.com/api/1/vehicles/1/vehicle_data?token=#{secret}",
           query: [token: secret],
           headers: [{"authorization", "Bearer #{secret}"}],
           opts: [access_token: secret]
         }}
      )

    inspected = inspect(error, pretty: true)

    refute inspected =~ secret
    assert inspected =~ "[redacted]"
  end

  test "redacts access tokens when directly constructed errors are inspected" do
    secret = "secret-access-token"

    error = %Error{
      reason: :vehicle_unavailable,
      env: %Tesla.Env{
        method: :get,
        url: "https://owner-api.teslamotors.com/api/1/vehicles/1/vehicle_data?token=#{secret}",
        query: [token: secret],
        headers: [{"authorization", "Bearer #{secret}"}],
        opts: [access_token: secret]
      }
    }

    inspected = inspect(error, pretty: true)

    refute inspected =~ secret
    assert inspected =~ "[redacted]"
  end

  test "response bodies, cookies, messages, locations and vehicle identifiers stay out of diagnostics" do
    secret = "private-example"

    env = %Tesla.Env{
      method: :get,
      status: 502,
      url:
        "https://user:#{secret}@owner.example.com/api/1/vehicles/#{secret}/vehicle_data?x=#{secret}##{secret}",
      query: [lat: secret, lon: secret],
      headers: [{"Set-Cookie", secret}],
      body: %{"error" => %{"message" => secret}}
    }

    {:error, error} = Error.into({:ok, env}, :token_refresh)
    assert inspect(error) =~ "502"
    refute inspect(error) =~ secret
    refute Exception.message(error) =~ secret
    refute inspect(%Error{message: secret, reason: {:opaque, secret}, env: env}) =~ secret
    text = TeslaApi.format_log(env, {:error, {:opaque, secret}}, 10) |> IO.iodata_to_binary()
    assert text =~ "vehicles/[redacted]/vehicle_data"
    refute text =~ secret
  end

  test "keeps non-sensitive Tesla env details when inspected" do
    {:error, error} =
      Error.into(
        {:ok,
         %Tesla.Env{
           method: :get,
           url: "https://owner-api.teslamotors.com/api/1/vehicles/1/vehicle_data",
           query: [endpoints: "charge_state"],
           headers: [{"x-request-id", "request-id"}],
           opts: [receive_timeout: 35_000]
         }}
      )

    inspected = inspect(error, pretty: true)

    assert inspected =~ "charge_state"
    assert inspected =~ "request-id"
    assert inspected =~ "35000"
  end
end
