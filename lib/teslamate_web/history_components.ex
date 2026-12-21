defmodule TeslaMateWeb.HistoryComponents do
  @moduledoc false

  use Phoenix.Component
  use TeslaMateWeb, :verified_routes

  alias TeslaMate.Fleet
  import TeslaMateWeb.PlatformComponents, only: [range_picker: 1]

  @kinds %{
    trips: [
      {"all", "全部行程"},
      {"short", "短途 · 不足 5 km"},
      {"long", "长途 · 至少 100 km"},
      {"night", "夜间出发 · 22–06 时"},
      {"weekend", "周末出发"}
    ],
    charging: [
      {"all", "全部充电"},
      {"unpriced", "待补费用"},
      {"priced", "已记费用"},
      {"fast", "快充"},
      {"regular", "非快充"},
      {"unknown", "类型未知"}
    ]
  }

  attr :view, :atom, required: true
  attr :report, :map, required: true

  def filters(assigns) do
    assigns = assign(assigns, :options, @kinds[assigns.view])

    ~H"""
    <div class="report-toolbar history-toolbar">
      <.range_picker days={@report.days} />
      <div class="history-tools">
        <form id="history-filter" phx-change="select_kind" phx-auto-recover="ignore">
          <label for="history-kind"><i class="mdi mdi-filter-variant"></i> 筛选</label>
          <div class="select">
            <select id="history-kind" name="kind">
              <option :for={{value, label} <- @options} value={value} selected={value == @report.kind}>
                <%= label %>
              </option>
            </select>
          </div>
        </form>
        <a
          :if={@report.car.id > 0}
          class="button history-export"
          href={export_path(@view, @report)}
          download
          title="导出筛选范围内的全部记录"
        >
          <i class="mdi mdi-download"></i> 导出 CSV
        </a>
      </div>
    </div>
    """
  end

  defp export_path(view, report) do
    params = with_kind([car: report.car.id, days: report.days], view, report.kind)

    case view do
      :trips -> ~p"/exports/trips.csv?#{params}"
      :charging -> ~p"/exports/charging.csv?#{params}"
    end
  end

  attr :view, :atom, required: true
  attr :report, :map, required: true

  def pagination(assigns) do
    {id, page_label} = if assigns.view == :trips, do: {"trip", "行程明细"}, else: {"charge", "充电会话"}
    assigns = assign(assigns, id: id, label: page_label, pages: assigns.report.pagination)

    ~H"""
    <nav id={"#{@id}-pagination"} class="trip-pagination" aria-label={"#{@label}分页"}>
      <p class="trip-pagination__summary" aria-live="polite">
        第 <%= @pages.from %>–<%= @pages.to %> 条，共 <%= @pages.total_count %> 条
        <span>每页 <%= @pages.page_size %> 条</span>
      </p>
      <div class="trip-pagination__controls">
        <span class="trip-pagination__page" aria-live="polite">
          第 <%= @pages.page %> / <%= @pages.total_pages %> 页
        </span>
        <div class="trip-pagination__actions">
          <%= for {key, label, page, disabled} <- pagination_links(@pages) do %>
            <span :if={disabled} id={"#{@view}-#{key}"} aria-disabled="true"><%= label %></span>
            <.link
              :if={!disabled}
              id={"#{@view}-#{key}"}
              patch={list_path(@view, @report.car.id, @report.days, @report.kind, page)}
            >
              <%= label %>
            </.link>
          <% end %>
        </div>
      </div>
    </nav>
    """
  end

  defp pagination_links(%{page: page, total_pages: total_pages}) do
    [
      {"first", "首页", 1, page == 1},
      {"previous", "上一页", page - 1, page == 1},
      {"next", "下一页", page + 1, page == total_pages},
      {"last", "末页", total_pages, page == total_pages}
    ]
  end

  def detail_path(:bill, id, report) do
    params = with_kind([days: report.days, page: report.pagination.page], :charging, report.kind)
    ~p"/charging/#{id}/cost?#{params}"
  end

  def detail_path(view, id, report) do
    params = with_kind([days: report.days, page: report.pagination.page], view, report.kind)

    case view do
      :trips -> ~p"/trips/#{id}?#{params}"
      :charging -> ~p"/charging/#{id}?#{params}"
    end
  end

  def list_path(view, car_id, days, kind, page \\ nil) do
    params = [car: car_id, days: days]
    params = if page, do: params ++ [page: page], else: params
    params = with_kind(params, view, kind)

    case view do
      :trips -> ~p"/trips?#{params}" <> if(page, do: "#trip-list", else: "")
      :charging -> ~p"/charging?#{params}" <> if(page, do: "#charge-list", else: "")
    end
  end

  defp with_kind(params, view, kind) do
    case Fleet.normalize_kind(view, kind) do
      "all" -> params
      value -> params ++ [kind: value]
    end
  end

  def slope(%{ascent: nil, descent: nil}), do: "—"

  def slope(drive),
    do:
      "#{if drive.ascent, do: "+#{drive.ascent}", else: "—"} / #{if drive.descent, do: "-#{drive.descent}", else: "—"} m"

  def charge_type(true), do: "快充"
  def charge_type(false), do: "非快充"
  def charge_type(_), do: "类型未知"

  def level(nil), do: "—"
  def level(value), do: "#{value}%"
end
