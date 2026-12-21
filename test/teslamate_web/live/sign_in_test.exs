defmodule TeslaMateWeb.SignInLiveTest do
  use TeslaMateWeb.ConnCase

  @moduletag :signed_in

  defp start_api(name) do
    api_name = :"api_#{name}"

    {:ok, _pid} = start_supervised({ApiMock, name: api_name, pid: self()})

    %{api: {ApiMock, api_name}}
  end

  setup %{test: name, conn: conn} do
    params = start_api(name)
    conn = put_connect_params(conn, params)
    [conn: conn]
  end

  test "conceals both legacy inputs and never echoes a server proxy key", %{conn: conn} do
    before = System.get_env("TOKEN")

    on_exit(fn ->
      if before, do: System.put_env("TOKEN", before), else: System.delete_env("TOKEN")
    end)

    System.delete_env("TOKEN")
    {:ok, view, _html} = live(conn, "/admin/tesla-account")
    assert has_element?(view, "input[type=password][name='tokens[access]']")
    assert has_element?(view, "input[type=password][name='tokens[refresh]']")

    html =
      render_change(view, :validate, %{
        tokens: %{access: "input-private-access", refresh: "input-private-refresh"}
      })

    refute html =~ "input-private"

    System.put_env("TOKEN", "proxy-value-for-test")
    {:ok, view, html} = live(conn, "/admin/tesla-account")
    refute html =~ "proxy-value-for-test"
    refute has_element?(view, "input[type=password]")
  end

  test "uses submitted tokens when a change event is still in flight", %{conn: conn} do
    {:ok, view, _} = live(conn, "/admin/tesla-account")
    render_change(view, :validate, %{tokens: %{access: "old", refresh: "old"}})
    render_submit(view, :sign_in, %{tokens: %{access: "final", refresh: "new"}})
    assert_receive {ApiMock, {:sign_in, %TeslaMate.Auth.Tokens{access: "final", refresh: "new"}}}
    assert_redirect(view, "/dashboard", 1000)
  end

  test "signs in with api tokens", %{conn: conn} do
    assert {:ok, view, _html} = live(conn, "/admin/tesla-account")

    render_change(view, :validate, %{tokens: %{access: "$access", refresh: "$refresh"}})
    render_submit(view, :sign_in, %{})

    assert_receive {ApiMock,
                    {:sign_in, %TeslaMate.Auth.Tokens{access: "$access", refresh: "$refresh"}}}

    assert_redirect(view, "/dashboard", 1000)
  end
end
