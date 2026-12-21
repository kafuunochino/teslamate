defmodule TeslaMateWeb.MapSettingsTest do
  use TeslaMateWeb.ConnCase

  alias TeslaMate.Maps

  setup do
    start_supervised!(TeslaMate.Vault)
    :ok
  end

  test "shows provider-specific fields without applying drafts", %{conn: conn} do
    assert {:ok, view, _} = live(conn, "/admin/settings")
    refute has_element?(view, "#amap-credentials")
    view |> form("#map-settings-form", map_settings: %{provider: "amap"}) |> render_change()
    assert has_element?(view, "#amap-credentials")
    assert Maps.browser_config() == %{provider: "openstreetmap"}

    view
    |> form("#map-settings-form",
      map_settings: %{provider: "amap", amap_key: "", amap_security_code: ""}
    )
    |> render_submit()

    assert render(view) =~ "启用高德地图前请填写此项"
    assert Maps.browser_config() == %{provider: "openstreetmap"}
  end

  test "applies only on submit and never renders saved secrets", %{conn: conn} do
    key = String.duplicate("a", 32)
    code = String.duplicate("b", 32)
    assert {:ok, view, _} = live(conn, "/admin/settings")
    render_change(view, "map_draft", %{"map_settings" => %{"provider" => "amap"}})

    view
    |> form("#map-settings-form",
      map_settings: %{provider: "amap", amap_key: key, amap_security_code: code}
    )
    |> render_submit()

    assert_redirect(view, "/admin/settings")
    assert Maps.browser_config().provider == "amap"
    assert {:ok, _view, html} = live(conn, "/admin/settings")
    assert html =~ "已保存，留空保留"
    refute html =~ key
    refute html =~ code
  end

  test "retains newly typed credentials while editing and after a failed submit", %{conn: conn} do
    key = String.duplicate("c", 32)
    assert {:ok, view, _} = live(conn, "/admin/settings")

    render_change(view, "map_draft", %{
      "map_settings" => %{"provider" => "amap", "amap_key" => key, "amap_security_code" => ""}
    })

    assert has_element?(view, "input[name='map_settings[amap_key]'][value='#{key}']")

    render_submit(view, "save_map_settings", %{
      "map_settings" => %{"provider" => "amap", "amap_key" => key, "amap_security_code" => ""}
    })

    assert has_element?(view, "input[name='map_settings[amap_key]'][value='#{key}']")
    assert Maps.browser_config() == %{provider: "openstreetmap"}
  end

  @tag platform_role: :member
  test "members cannot open map settings", %{conn: conn} do
    assert conn |> get("/admin/settings") |> response(404)
  end

  test "automatic geocoding is opt-in on the passive installation, independent of map provider",
       %{conn: conn, current_user: admin} do
    old = Application.get_env(:teslamate, :activity_only)
    Application.put_env(:teslamate, :activity_only, true)
    on_exit(fn -> Application.put_env(:teslamate, :activity_only, old) end)
    refute Maps.geocoding_enabled?()
    assert {:error, :forbidden} = Maps.set_geocoding(TeslaMate.AccountFixtures.member(), true)

    assert {:ok, _} =
             Maps.update_settings(admin, %{
               "provider" => "openstreetmap",
               "external_geocoding" => true
             })

    refute Maps.geocoding_enabled?()
    assert {:ok, view, _} = live(conn, "/admin/settings")
    assert has_element?(view, "#address-privacy", "外部地址查询 · 已关闭")
    assert has_element?(view, "#global_settings_language[disabled]")
    view |> element("#address-privacy button[data-confirm]") |> render_click()
    assert Maps.geocoding_enabled?()
    view |> element("#address-privacy button") |> render_click()
    refute Maps.geocoding_enabled?()

    assert {:error, :geocoding_disabled} =
             TeslaMate.Locations.find_address(%{latitude: 1.2, longitude: 2.3})

    assert :ok = TeslaMate.Locations.refresh_addresses("zh")
    assert {:error, :geocoding_disabled} = TeslaMate.Locations.Geocoder.reverse_lookup(1.2, 2.3)
    assert Maps.browser_config() == %{provider: "openstreetmap"}
  end
end
