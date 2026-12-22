defmodule TeslaMateWeb.LayoutViewTest do
  # ConnCase starts a named endpoint, shared with the error page tests.
  use TeslaMateWeb.ConnCase, async: false

  test "navigation stays live inside the same session and rechecks admin rights over HTTP", %{
    conn: conn
  } do
    for {source, live, http} <- [
          {"/dashboard", "/battery", "/admin/settings"},
          {"/sleep?from=2024-09-01&to=2024-09-30", "/garage", "/admin/settings"},
          {"/admin/settings", "/admin/users", "/dashboard"}
        ] do
      doc = conn |> get(source) |> html_response(200) |> Floki.parse_document!()
      assert Floki.find(doc, ".sidebar-nav a[href='#{live}'][data-phx-link='redirect']") != []

      for path <- [http, "/account", "/tesla-account"] do
        assert Floki.find(doc, ".sidebar-nav a[href='#{path}']:not([data-phx-link])") != []
      end
    end
  end
end
