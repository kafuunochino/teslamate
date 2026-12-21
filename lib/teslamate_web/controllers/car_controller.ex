defmodule TeslaMateWeb.CarController do
  use TeslaMateWeb, :controller

  require Logger
  import Phoenix.LiveView.Controller

  alias TeslaMate.Api, warn: false
  alias TeslaMate.{Log, Vehicles}

  plug :redirect_if_importing when action in [:index]
  plug :fetch_signed_in when action in [:index]
  plug :redirect_unless_signed_in when action in [:index]

  action_fallback TeslaMateWeb.FallbackController

  def index(conn, _) do
    live_render(conn, TeslaMateWeb.CarLive.Index,
      session: %{
        "settings" => conn.assigns[:settings],
        "locale" => get_session(conn, :locale),
        "user_session_token" => get_session(conn, :user_session_token)
      }
    )
  end

  def suspend_logging(conn, %{"id" => id}), do: command(conn, id, &Vehicles.suspend_logging/1)
  def resume_logging(conn, %{"id" => id}), do: command(conn, id, &Vehicles.resume_logging/1)

  defp command(conn, id, action) do
    car = Log.get_car!(id)

    case action.(car.id) do
      :ok ->
        send_resp(conn, :no_content, "")

      {:error, reason} ->
        Logger.info("Collector command failed: #{inspect(reason)}", car_id: car.id)

        conn
        |> put_status(:precondition_failed)
        |> render("command_failed.json", reason: reason)
    end
  end

  case Mix.env() do
    :test -> defp fetch_signed_in(conn, _opts), do: conn
    _ -> defp fetch_signed_in(conn, _opts), do: assign(conn, :signed_in?, Api.signed_in?())
  end

  defp redirect_if_importing(conn, _) do
    case Application.get_env(:teslamate, :import_directory) do
      nil -> conn
      _ -> conn |> redirect(to: import_page(conn)) |> halt()
    end
  end

  defp redirect_unless_signed_in(%Plug.Conn{assigns: %{signed_in?: true}} = conn, _), do: conn

  defp redirect_unless_signed_in(conn, _opts) do
    conn
    |> redirect(to: Routes.live_path(conn, TeslaMateWeb.SignInLive.Index))
    |> halt()
  end

  defp import_page(conn), do: Routes.live_path(conn, TeslaMateWeb.ImportLive.Index)
end
