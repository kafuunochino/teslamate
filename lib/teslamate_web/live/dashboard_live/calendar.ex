defmodule TeslaMateWeb.DashboardLive.Calendar do
  use TeslaMateWeb, :live_view

  alias TeslaMate.{ActivityCalendar, Fleet, Repo}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(page_title: "用车日历") |> TeslaMateWeb.VisibleRefresh.attach(&refresh/1)}
  end

  @impl true
  def handle_params(params, _, socket) do
    {:noreply, socket |> assign(car_id: params["car"], requested: params["date"]) |> refresh()}
  end

  @impl true
  def handle_event("select_vehicle", %{"vehicle" => %{"id" => id}}, socket) do
    {:noreply, push_patch(socket, to: ~p"/calendar?car=#{id}")}
  end

  def handle_event("date", %{"date" => date}, socket) when is_binary(date) do
    {:noreply, push_patch(socket, to: ~p"/calendar?car=#{socket.assigns.car_id}&date=#{date}")}
  end

  def handle_event(
        "year",
        %{"year" => value},
        %{assigns: %{report: %{date: day} = report}} = socket
      ) do
    year = Repo.parse_id(value, :smallint)

    if year >= report.first.year and year <= report.today.year do
      last = Date.days_in_month(Date.new!(year, day.month, 1))
      target = Date.new!(year, day.month, min(day.day, last))
      {:noreply, push_patch(socket, to: calendar_path(report, target))}
    else
      {:noreply, socket}
    end
  end

  defp refresh(socket) do
    %{current_user: user, car_id: id, requested: date} = socket.assigns
    report = ActivityCalendar.read(user, id, date)

    if report.car do
      peak = Enum.max([1 | Enum.map(report.months, & &1.km)])

      assign(socket,
        report: report,
        car_id: report.car.id,
        peak: peak,
        requested: Date.to_iso8601(report.date)
      )
    else
      assign(socket, report: report, car_id: nil, requested: nil)
    end
  end

  defp calendar_path(report, date),
    do: ~p"/calendar?car=#{report.car.id}&date=#{Date.to_iso8601(date)}"

  defp clock(dt), do: dt |> DateTime.shift_zone!("Asia/Shanghai") |> Calendar.strftime("%H:%M")
  defp day_label(day), do: Calendar.strftime(day, "%Y 年 %-m 月 %-d 日")

  defp cells(day) do
    first = Date.beginning_of_month(day)

    List.duplicate(nil, Date.day_of_week(first) - 1) ++
      Enum.to_list(Date.range(first, Date.end_of_month(day)))
  end

  defp day_title(date, nil), do: day_label(date) <> " · 无活动记录"

  defp day_title(date, row) do
    "#{day_label(date)} · #{row.drives} 次行程 · #{distance(row.km)} · #{row.charges} 次充电 · #{row.updates} 条版本记录"
  end

  defp software_label(%{end_date: nil}), do: "未记录完成时间"

  defp software_label(update) do
    case DateTime.diff(update.end_date, update.start_date) do
      seconds when seconds < 1 -> "首次检测到该版本"
      seconds when seconds < 60 -> "#{seconds} 秒"
      seconds -> duration(round(seconds / 60))
    end
  end

  defp month_target(report, :prior) do
    day = report.date |> Date.beginning_of_month() |> Date.add(-1)
    if day.year >= report.first.year, do: day
  end

  defp month_target(report, :next) do
    day = report.date |> Date.end_of_month() |> Date.add(1)
    unless Date.after?(day, report.today), do: day
  end
end
