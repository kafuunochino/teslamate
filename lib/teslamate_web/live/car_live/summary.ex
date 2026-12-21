defmodule TeslaMateWeb.CarLive.Summary do
  use TeslaMateWeb, :live_view

  use Gettext, backend: TeslaMateWeb.Gettext

  alias TeslaMate.Vehicles.Vehicle.Summary
  alias TeslaMate.Vehicles.Vehicle
  alias TeslaMate.{Vehicles, Convert}

  on_mount {TeslaMateWeb.InitAssigns, :locale}
  on_mount {TeslaMateWeb.UserAuth, :ensure_admin}

  @impl true
  def mount(_params, %{"car_id" => id} = session, socket) do
    # Resolve the current local snapshot after the admin session check.
    # Do not send a serialized copy of the car or its location in a token.
    case Vehicles.summary(id) do
      %Summary{car: %{id: ^id}} = summary -> mount_summary(summary, session, socket)
      _ -> {:ok, redirect(socket, to: ~p"/dashboard")}
    end
  end

  defp mount_summary(%Summary{car: car} = summary, session, socket) do
    if connected?(socket) do
      :ok = Vehicles.subscribe_to_summary(car.id)
      :ok = Vehicles.subscribe_to_fetch(car.id)
    end

    busy? = Vehicle.busy?(car.id)

    assigns = %{
      car: car,
      summary: summary,
      fetching: busy?,
      fetch_status: busy?,
      fetch_start: System.monotonic_time(),
      fetch_timer: nil,
      settings: session["settings"],
      translate_state: &translate_state/1,
      duration: humanize_duration(summary.since),
      duration_timer: nil,
      error: nil,
      error_timeout: nil,
      loading: false
    }

    {:ok, socket |> assign(assigns) |> schedule_duration()}
  end

  @impl true
  def handle_event(action, _, %{assigns: %{loading: false}} = socket)
      when action in ["suspend_logging", "resume_logging"] do
    cancel_timer(socket.assigns.error_timeout)
    car_id = socket.assigns.car.id

    {:noreply,
     socket
     |> assign(loading: true, error_timeout: nil, error: nil)
     |> start_async(:command, fn ->
       if action == "suspend_logging",
         do: Vehicles.suspend_logging(car_id),
         else: Vehicles.resume_logging(car_id)
     end)}
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:command, {:ok, :ok}, socket),
    do: {:noreply, assign(socket, loading: false)}

  def handle_async(:command, result, socket) do
    reason =
      case result do
        {:ok, {:error, reason}} -> reason
        _ -> :collector_unavailable
      end

    {:noreply,
     assign(socket,
       error: error_to_str(reason),
       loading: false,
       error_timeout: :erlang.start_timer(5_000, self(), :hide_error)
     )}
  end

  @impl true
  def handle_info({:update_duration, since}, %{assigns: %{summary: %{since: since}}} = socket) do
    {:noreply, socket |> assign(duration: humanize_duration(since)) |> schedule_duration()}
  end

  def handle_info({:update_duration, _}, socket), do: {:noreply, socket}

  def handle_info({:timeout, ref, :hide_error}, %{assigns: %{error_timeout: ref}} = socket) do
    {:noreply, assign(socket, error: nil, error_timeout: nil)}
  end

  def handle_info(%Summary{since: since} = summary, socket) do
    changed = socket.assigns.summary.since != since
    socket = assign(socket, summary: summary, duration: humanize_duration(since))
    {:noreply, if(changed, do: schedule_duration(socket), else: socket)}
  end

  def handle_info({:status, true}, socket) do
    cancel_timer(socket.assigns.fetch_timer)

    assigns = %{
      fetching: true,
      fetch_status: true,
      fetch_start: System.monotonic_time(),
      fetch_timer: nil
    }

    {:noreply, assign(socket, assigns)}
  end

  # Note: this must be smaller than the @driving_interval
  @min_spinner_visibility_ms 1000

  def handle_info({:status, false}, socket) do
    fetch_duration =
      (System.monotonic_time() - socket.assigns.fetch_start) /
        System.convert_time_unit(1, :millisecond, :native)

    # The spinner stays visible briefly, the pause action should become
    # available as soon as the actual read completes.
    cancel_timer(socket.assigns.fetch_timer)

    timer =
      case @min_spinner_visibility_ms - fetch_duration do
        diff when 0 < diff -> :erlang.start_timer(round(diff), self(), :stop_spinner)
        _ -> nil
      end

    {:noreply,
     assign(socket, fetching: false, fetch_status: not is_nil(timer), fetch_timer: timer)}
  end

  def handle_info({:timeout, ref, :stop_spinner}, %{assigns: %{fetch_timer: ref}} = socket) do
    {:noreply, assign(socket, fetch_status: false, fetch_timer: nil)}
  end

  def handle_info({:timeout, _, event}, socket) when event in [:stop_spinner, :hide_error],
    do: {:noreply, socket}

  def format_tpms(bar, :psi) when is_number(bar) do
    "#{Float.round(bar * 14.5038, 1)} PSI"
  end

  def format_tpms(bar, :bar) when is_number(bar) do
    "#{Float.round(bar, 1)} Bar"
  end

  def format_tpms(_, _), do: "—"

  def format_car_title(display_name, vin) when display_name in [nil, ""] do
    label = gettext("VIN %{vin}", vin: vin)
    {label, label}
  end

  def format_car_title(display_name, vin) do
    {display_name, gettext("VIN %{vin}", vin: String.slice(vin, -6, 6))}
  end

  defp translate_state(:start), do: ""
  defp translate_state(:driving), do: gettext("driving")
  defp translate_state(:charging), do: gettext("charging")
  defp translate_state(:updating), do: gettext("updating")
  defp translate_state(:suspended), do: gettext("falling asleep")
  defp translate_state(:online), do: gettext("online")
  defp translate_state(:offline), do: gettext("offline")
  defp translate_state(:asleep), do: gettext("asleep")
  defp translate_state(:unavailable), do: gettext("unavailable")

  defp error_to_str(:unlocked), do: gettext("Car is unlocked")
  defp error_to_str(:doors_open), do: gettext("Doors are open")
  defp error_to_str(:trunk_open), do: gettext("Trunk is open")
  defp error_to_str(:sentry_mode), do: gettext("Sentry mode is enabled")
  defp error_to_str(:preconditioning), do: gettext("Preconditioning")
  defp error_to_str(:dogmode), do: gettext("Dog mode is enabled")
  defp error_to_str(:user_present), do: gettext("Driver present")
  defp error_to_str(:downloading_update), do: gettext("Downloading update")
  defp error_to_str(:update_in_progress), do: gettext("Update in progress")
  defp error_to_str(:busy), do: "正在采集车辆数据，请稍后再试"
  defp error_to_str(:collector_unavailable), do: "采集器已暂停或不可用"

  defp error_to_str({:too_many_request, seconds}) when is_integer(seconds),
    do: "已达请求频率上限，#{seconds} 秒后重试"

  defp error_to_str(:too_many_request), do: "已达请求频率上限，请稍后重试"
  defp error_to_str(:timeout), do: gettext("Timeout")
  defp error_to_str(_other), do: gettext("An error occurred")

  defp cancel_timer(nil), do: :ok
  defp cancel_timer(ref) when is_reference(ref), do: Process.cancel_timer(ref)

  defp schedule_duration(socket) do
    cancel_timer(socket.assigns.duration_timer)
    since = socket.assigns.summary.since
    # Once only minutes are shown, update at minute boundaries. Every
    # server message also incurs an authenticated session recheck.
    timer =
      if connected?(socket) && since do
        seconds = DateTime.diff(DateTime.utc_now(), since, :second)
        delay = if seconds >= 60, do: 60 - rem(seconds, 60), else: 1
        Process.send_after(self(), {:update_duration, since}, :timer.seconds(delay))
      end

    assign(socket, duration_timer: timer)
  end

  defp humanize_duration(nil), do: nil

  defp humanize_duration(date) do
    case DateTime.utc_now() |> DateTime.diff(date, :second) do
      dur when dur < 5 ->
        nil

      dur when dur >= 60 ->
        dur |> Convert.sec_to_str() |> Enum.reject(&String.ends_with?(&1, "s"))

      dur ->
        dur |> Convert.sec_to_str()
    end
  end
end
