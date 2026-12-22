defmodule TeslaMateWeb.CarView do
  use TeslaMateWeb, :view

  # Never forward provider errors, vehicle payloads or internal exceptions.
  @public_reasons ~w(activity_only busy charging_in_progress collector_unavailable
    dogmode doors_open downloading_update power_usage preconditioning sentry_mode
    too_many_request trunk_open unlocked update_in_progress user_present vehicle_not_parked)a

  def render("command_failed.json", %{reason: reason}) when reason in @public_reasons do
    %{error: reason}
  end

  def render("command_failed.json", _), do: %{error: :collector_unavailable}
end
