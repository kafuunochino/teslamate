defmodule TeslaMateWeb.ReportRefreshTest do
  use TeslaMateWeb.ConnCase, async: false
  import Mock
  alias TeslaMate.{Accounts, Fleet}

  test "events validate the session without issuing a last_seen write per event", %{conn: conn} do
    {:ok, view, _} = live(conn, "/sleep")
    pid = self()

    with_mock Accounts, [:passthrough],
      touch_session: fn _ ->
        send(pid, :touch)
        :ok
      end do
      render_click(view, :refresh)
      render_click(view, :refresh)
      refute_received :touch
      send(view.pid, :check_account_session)
      assert_receive :touch
    end
  end

  test "a temporary database failure blocks the event and a retry clears the notice", %{
    conn: conn
  } do
    {:ok, view, _} = live(conn, "/sleep")

    with_mock Accounts, [:passthrough],
      get_user_by_session_token: fn _ ->
        raise DBConnection.ConnectionError, message: "private connection details"
      end do
      html = render_click(view, :refresh)
      assert html =~ "暂时无法验证登录状态"
      refute html =~ "private connection details"
    end

    refute render_click(view, :refresh) =~ "暂时无法验证登录状态"

    with_mock Fleet, [:passthrough],
      sleep: fn _, _, _, _ ->
        raise DBConnection.ConnectionError, message: "private query details"
      end do
      html = render_click(view, :refresh)
      assert html =~ "读取暂时中断"
      refute html =~ "private query details"
    end

    refute render_click(view, :refresh) =~ "读取暂时中断"
  end
end
