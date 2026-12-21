defmodule TeslaMateWeb.GeoFenceIsolationTest do
  use TeslaMateWeb.ConnCase, async: false
  alias TeslaMate.{Locations, Repo}
  alias TeslaMate.Accounts.User

  setup %{current_user: owner} do
    other =
      Repo.insert!(%User{
        email: "other-#{System.unique_integer([:positive])}@example.com",
        name: "Other User",
        role: :member,
        password_hash: "test-only",
        password_changed_at: DateTime.utc_now()
      })

    {:ok, own} =
      Locations.create_geofence(owner, %{
        name: "Own Place",
        latitude: 26.64,
        longitude: 106.63,
        radius: 100
      })

    {:ok, foreign} =
      Locations.create_geofence(other, %{
        name: "Secret Place",
        latitude: 36.64,
        longitude: 116.63,
        radius: 100
      })

    %{own: own, foreign: foreign, other: other}
  end

  @tag platform_role: :member
  test "member list and direct edit cannot expose another user's place", %{
    conn: conn,
    own: own,
    foreign: foreign
  } do
    {:ok, view, html} = live(conn, "/geo-fences")
    assert html =~ own.name
    refute html =~ foreign.name

    assert {:error, {:redirect, %{to: "/geo-fences"}}} =
             live(conn, "/geo-fences/#{foreign.id}/edit")

    render_click(view, "delete", %{"id" => foreign.id})
    assert Repo.get(TeslaMate.Locations.GeoFence, foreign.id)
  end

  @tag platform_role: :member
  test "a member can type coordinates without the map and invalid coordinates cannot be saved", %{
    conn: conn,
    own: own
  } do
    {:ok, view, html} = live(conn, "/geo-fences/#{own.id}/edit")
    refute html =~ "/admin/geo-fences"
    assert has_element?(view, "#geo_fence_latitude[type=number]")
    render_submit(view, "save", %{"geo_fence" => %{"longitude" => "180.01", "latitude" => "91"}})
    assert has_element?(view, ".help.is-danger")
    assert Locations.get_geofence!(own.id).longitude == own.longitude

    # No confirmation can be replayed from a dismissed or unrelated form.
    render_click(view, "calc-costs", %{"result" => "yes"})
    assert Locations.get_geofence!(own.id).latitude == own.latitude

    render_submit(view, "save", %{
      "geo_fence" => %{"longitude" => "119.002346", "latitude" => "-12.002345"}
    })

    assert_redirect(view, "/geo-fences")
    assert Locations.get_geofence!(own.id).latitude == Decimal.new("-12.002345")
    assert Locations.get_geofence!(own.id).longitude == Decimal.new("119.002346")
  end

  test "search, pricing and place links stay within the current session", %{
    conn: conn,
    own: own,
    foreign: foreign
  } do
    {:ok, view, _} = live(conn, "/admin/geo-fences")
    assert has_element?(view, "a[href='/admin/geo-fences/#{own.id}/edit']")
    refute has_element?(view, "a[href='/admin/geo-fences/#{foreign.id}/edit']")
    render_change(view, "filter", %{"q" => "Secret"})
    refute has_element?(view, "tbody tr")
    render_change(view, "filter", %{"q" => "OWN"})
    assert has_element?(view, "tbody tr", own.name)
  end

  @tag platform_role: :member
  test "new fence ignores a forged owner and does not initialize from other cars", %{
    conn: conn,
    current_user: user,
    other: other
  } do
    {:ok, view, html} = live(conn, "/geo-fences/new")
    assert html =~ ~s(data-latitude="0.0")

    render_submit(view, "save", %{
      "geo_fence" => %{
        "name" => "New own place",
        "latitude" => "26.64",
        "longitude" => "106.63",
        "radius" => "100",
        "user_id" => to_string(other.id)
      }
    })

    assert_redirect(view, "/geo-fences")
    fence = Repo.get_by!(TeslaMate.Locations.GeoFence, name: "New own place")
    assert fence.user_id == user.id
  end
end
