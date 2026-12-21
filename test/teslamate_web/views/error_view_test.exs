defmodule TeslaMateWeb.ErrorViewTest do
  use TeslaMateWeb.ConnCase, async: true

  # Bring render/3 and render_to_string/3 for testing custom views
  import Phoenix.View

  test "renders 404.html" do
    assert render_to_string(TeslaMateWeb.ErrorView, "404.html", []) == "Not Found"
  end

  test "renders 500.html" do
    assert render_to_string(TeslaMateWeb.ErrorView, "500.html", []) == "Internal Server Error"
  end

  test "an HTTP error renders an independent page with no session or exception data", %{
    conn: conn
  } do
    html = render_to_string(TeslaMateWeb.ErrorView, "500.html", conn: conn, reason: "sensitive")
    assert html =~ "暂时无法加载"
    assert html =~ "500"
    assert html =~ ~s(href="/dashboard")
    refute html =~ "sensitive"
    refute html =~ "app.js"
  end

  test "a denial does not disclose the route or authenticated navigation", %{conn: conn} do
    conn = %{conn | request_path: "/admin/users"}
    body = conn |> TeslaMateWeb.FallbackController.not_found() |> html_response(404)
    assert body =~ "找不到这个页面"
    refute body =~ "/admin/users"
    assert length(Regex.scan(~r/<html /, body)) == 1
  end
end
