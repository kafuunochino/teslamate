defmodule TeslaMateWeb.Plugs.PutSessionTest do
  use TeslaMateWeb.ConnCase

  setup do
    previous = Application.fetch_env!(:gettext, :default_locale)
    Application.put_env(:gettext, :default_locale, "zh_Hans")
    on_exit(fn -> Application.put_env(:gettext, :default_locale, previous) end)
  end

  test "uses the release locale on the first render and connected LiveView", %{conn: conn} do
    response = get(conn, "/admin/settings")
    assert get_session(response, :gettext_locale) == "zh_Hans"
    assert get_session(response, :cldr_locale) == "zh-Hans"

    assert response.resp_body |> Floki.parse_document!() |> Floki.find("title") |> Floki.text() =~
             "设置"

    assert {:ok, _view, html} = live(response)

    assert ["zh_Hans"] =
             html
             |> Floki.parse_document!()
             |> Floki.attribute("#global_settings_ui option[selected]", "value")
  end

  test "explicit choices and browser preferences still have precedence", %{conn: conn} do
    conn = put_req_header(conn, "accept-language", "fr-FR,fr;q=0.9")
    assert get_session(get(conn, "/dashboard"), :gettext_locale) == "fr"
    response = get(conn, "/dashboard?locale=de")
    assert get_session(response, :gettext_locale) == "de"
    assert get_session(get(response, "/dashboard"), :gettext_locale) == "de"
  end

  test "an unknown deployment locale falls back to the compiled default", %{conn: conn} do
    Application.put_env(:gettext, :default_locale, "unsupported-language")
    assert get_session(get(conn, "/dashboard"), :gettext_locale) == "en"
  end
end
