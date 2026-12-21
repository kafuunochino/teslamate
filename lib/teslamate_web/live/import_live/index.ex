defmodule TeslaMateWeb.ImportLive.Index do
  use TeslaMateWeb, :live_view

  defmodule Settings do
    use Ecto.Schema
    import Ecto.Changeset

    schema("settings", do: field(:timezone, :string))

    def changeset(attrs, timezones) do
      %__MODULE__{}
      |> cast(attrs, [:timezone])
      |> validate_required([:timezone])
      |> validate_inclusion(:timezone, timezones)
    end
  end

  alias TeslaMate.Import
  alias TeslaMate.Import.RejectedRow

  on_mount {TeslaMateWeb.InitAssigns, :locale}

  @impl true
  def mount(_params, %{"settings" => _}, socket) do
    socket = assign(socket, status: nil, page_title: gettext("TeslaFi Import"))

    if Import.enabled?() do
      browser_zone =
        if connected?(socket) do
          :ok = Import.subscribe()
          get_connect_params(socket)["tz"]
        end

      timezones = Timex.timezones()
      timezone = if browser_zone in timezones, do: browser_zone, else: get_timezone()

      {:ok,
       socket
       |> assign(timezones: timezones, default_timezone: timezone || "Etc/UTC")
       |> set_status(Import.get_status())}
    else
      {:ok, socket}
    end
  end

  @impl true
  def handle_event(_, _, %{assigns: %{status: nil}} = socket), do: {:noreply, socket}

  def handle_event("change", %{"settings" => attrs}, socket) when is_map(attrs) do
    {:noreply, assign(socket, :changeset, settings_for(socket, attrs))}
  end

  def handle_event(
        "import",
        %{"settings" => attrs},
        %{assigns: %{status: %{state: :idle} = status}} = socket
      )
      when is_map(attrs) do
    changeset = settings_for(socket, attrs)

    with {:ok, %Settings{timezone: timezone}} <- Ecto.Changeset.apply_action(changeset, :insert),
         :ok <- Import.run(timezone) do
      {:noreply, assign(socket, status: %{status | state: :running}, changeset: changeset)}
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, changeset: changeset)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, import_start_error(reason))}
    end
  end

  def handle_event("discard-interrupted-import", _params, socket) do
    case Import.discard_interrupted_run() do
      :ok ->
        {:noreply,
         socket
         |> set_status(Import.get_status())
         |> put_flash(:info, gettext("Interrupted import discarded."))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("The import can no longer be discarded."))}
    end
  end

  def handle_event("reload", _params, %{assigns: %{status: %{state: :idle}}} = socket) do
    :ok = Import.reload_directory()
    {:noreply, socket}
  end

  def handle_event(_, _, socket),
    do: {:noreply, put_flash(socket, :error, import_start_error(:not_allowed))}

  @impl true
  def handle_info(%Import.Status{} = status, socket) do
    {:noreply, set_status(socket, status)}
  end

  # Keep the selected time zone when re-reading an idle directory, but never
  # let client input replace the time zone of an interrupted run.
  defp set_status(socket, status) do
    case socket.assigns.status do
      %{resume_timezone: tz} when tz == status.resume_timezone ->
        assign(socket, status: status)

      _ ->
        timezone = status.resume_timezone || socket.assigns.default_timezone

        assign(socket,
          status: status,
          changeset: Settings.changeset(%{timezone: timezone}, socket.assigns.timezones)
        )
    end
  end

  defp settings_for(socket, attrs) do
    timezone = socket.assigns.status.resume_timezone || attrs["timezone"]
    Settings.changeset(%{timezone: timezone}, socket.assigns.timezones)
  end

  defp file_state(_, true), do: "已完成"
  defp file_state(:running, _), do: "处理中"
  defp file_state(:error, _), do: "未完成"
  defp file_state(:complete, _), do: "已跳过"
  defp file_state(:idle, _), do: "等待导入"

  defp state_label_for_import(:idle), do: "等待开始"
  defp state_label_for_import(:running), do: "正在导入"
  defp state_label_for_import(:complete), do: "导入结束"
  defp state_label_for_import(:error), do: "导入中断"

  defp rejection_reason(%RejectedRow{reason: :invalid_fields, fields: fields}) do
    gettext("invalid values for %{fields}", fields: Enum.join(fields, ", "))
  end

  defp rejection_reason(%RejectedRow{reason: :invalid_date}) do
    gettext("invalid date")
  end

  defp rejection_reason(%RejectedRow{reason: :ambiguous_local_time}) do
    gettext("ambiguous local time")
  end

  defp rejection_reason(%RejectedRow{reason: :nonexistent_local_time}) do
    gettext("nonexistent local time")
  end

  defp rejection_reason(%RejectedRow{reason: :invalid_timezone}) do
    gettext("date could not be converted in the selected time zone")
  end

  defp rejection_reason(%RejectedRow{reason: :column_count_mismatch}) do
    gettext("column count does not match the header")
  end

  defp rejection_reason(%RejectedRow{reason: :vehicle_conflict}) do
    gettext("row belongs to a different vehicle")
  end

  defp rejection_reason(%RejectedRow{}) do
    gettext("row could not be parsed")
  end

  defp import_error(:vehicle_data_incomplete) do
    gettext("No complete vehicle data was found in the import files.")
  end

  defp import_error(:vehicle_changed) do
    gettext("The import files contain data for more than one vehicle.")
  end

  defp import_error(:enoent), do: "找不到导入目录或文件，请检查挂载路径。"
  defp import_error(:eacces), do: "无法读取导入文件，请检查目录和文件的读取权限。"
  defp import_error(_), do: "导入未完成。请检查 CSV 的表头、分隔符和文件完整性，并查看服务日志。"

  defp import_start_error(:no_files), do: gettext("No import files were found.")

  defp import_start_error(:not_allowed) do
    gettext("The import is no longer idle. Reload and try again.")
  end

  defp import_start_error(_reason), do: gettext("The import could not be started.")

  defp get_timezone do
    case Timex.local() do
      %DateTime{time_zone: tz} -> tz
      _ -> nil
    end
  rescue
    _ ->
      # https://github.com/bitwalker/timex/issues/521
      nil
  end
end
