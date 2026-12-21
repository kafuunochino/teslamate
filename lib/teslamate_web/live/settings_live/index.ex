defmodule TeslaMateWeb.SettingsLive.Index do
  use TeslaMateWeb, :live_view

  require Logger

  alias TeslaMate.Settings.{GlobalSettings, CarSettings}
  alias TeslaMate.{Accounts, Settings, Updater, Api, Maps, Repo}
  alias TeslaMate.Accounts.Invitations

  on_mount {TeslaMateWeb.InitAssigns, :locale}

  @impl true
  def mount(_params, %{"settings" => settings}, socket) do
    map_preferences = Maps.preferences()

    assigns = %{
      registration_policy: Accounts.registration_policy(),
      invitations: Invitations.list(socket.assigns.current_user),
      new_invitation_codes: [],
      addresses_migrated?: addresses_migrated?(),
      car_settings: Settings.get_car_settings() |> prepare(),
      car: nil,
      global_settings: settings |> prepare(),
      update: Updater.get_update(),
      repository_check: :idle,
      refreshing_addresses?: false,
      saved: nil,
      refresh_error: nil,
      map_preferences: map_preferences,
      geocoding?: Maps.geocoding_enabled?(),
      map_form: %{
        "provider" => to_string(map_preferences.provider),
        "amap_key" => "",
        "amap_security_code" => ""
      },
      map_errors: %{},
      page_title: gettext("Settings")
    }

    {:ok, assign(socket, assigns)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    %{car_settings: settings, car: car} = socket.assigns

    requested = Repo.parse_id(params["car"], :smallint)

    selected =
      if Map.has_key?(settings, requested),
        do: requested,
        else: car || List.first(Enum.sort(Map.keys(settings)))

    {:noreply, assign(socket, car: selected)}
  end

  @impl true
  def handle_event("car", %{"id" => id}, socket) do
    case Repo.parse_id(id, :smallint) do
      selected when is_map_key(socket.assigns.car_settings, selected) ->
        {:noreply, add_params(socket, car: selected)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("registration_policy", %{"registration" => params}, socket) do
    case Accounts.set_registration_policy(
           socket.assigns.current_user,
           params["enabled"] == "true",
           params["require_invitation"] == "true"
         ) do
      {:ok, policy} ->
        {:noreply,
         socket |> assign(:registration_policy, policy) |> put_flash(:success, "注册设置已保存")}

      _ ->
        {:noreply, put_flash(socket, :error, "无法保存注册设置，请重新登录后重试")}
    end
  end

  def handle_event("generate_invitations", %{"invitation" => %{"quantity" => value}}, socket) do
    quantity = Repo.parse_id(value, :integer)

    case Invitations.generate(socket.assigns.current_user, quantity) do
      {:ok, codes} ->
        {:noreply,
         assign(socket,
           new_invitation_codes: codes,
           invitations: Invitations.list(socket.assigns.current_user)
         )}

      _ ->
        {:noreply, put_flash(socket, :error, "生成失败：每次可生成 1–100 个邀请码，且需要管理员权限")}
    end
  end

  def handle_event("refresh_invitations", _, socket),
    do:
      {:noreply,
       assign(
         socket,
         :invitations,
         Invitations.list(socket.assigns.current_user, socket.assigns.invitations.page)
       )}

  def handle_event("clear_invitation_codes", _, socket),
    do: {:noreply, assign(socket, :new_invitation_codes, [])}

  def handle_event("invitation_page", %{"page" => value}, socket) do
    page = max(Repo.parse_id(value, :integer), 1)

    {:noreply, assign(socket, :invitations, Invitations.list(socket.assigns.current_user, page))}
  end

  def handle_event("revoke_invitation", %{"id" => value}, socket) do
    result = Invitations.revoke(socket.assigns.current_user, Repo.parse_id(value))

    case result do
      {:ok, :ok} ->
        {:noreply,
         socket
         |> assign(
           :invitations,
           Invitations.list(
             socket.assigns.current_user,
             socket.assigns.invitations.page
           )
         )
         |> put_flash(:success, "邀请码已作废")}

      _ ->
        {:noreply, put_flash(socket, :error, "邀请码已使用或状态已变化，请刷新列表")}
    end
  end

  def handle_event("geocoding", %{"enabled" => choice}, socket)
      when choice in ["true", "false"] do
    case Maps.set_geocoding(socket.assigns.current_user, choice == "true") do
      :ok ->
        {:noreply,
         assign(socket, geocoding?: choice == "true", addresses_migrated?: addresses_migrated?())}

      _ ->
        {:noreply, put_flash(socket, :error, "未能更改地址查询设置")}
    end
  end

  def handle_event("map_draft", %{"map_settings" => params}, socket) do
    draft = Map.take(params, ["provider", "amap_key", "amap_security_code"])
    {:noreply, assign(socket, map_form: draft, map_errors: %{})}
  end

  def handle_event("save_map_settings", %{"map_settings" => params}, socket) do
    case Maps.update_settings(socket.assigns.current_user, params) do
      {:ok, _settings} ->
        # A full navigation also refreshes the provider-specific CSP and any
        # previously loaded SDK. Draft changes never reach the saved config.
        {:noreply,
         socket
         |> put_flash(:success, "地图设置已保存并应用")
         |> redirect(to: ~p"/admin/settings")}

      {:error, %Ecto.Changeset{} = changeset} ->
        errors = Ecto.Changeset.traverse_errors(changeset, fn {message, _opts} -> message end)

        {:noreply,
         assign(socket,
           map_errors: errors,
           map_form: Map.take(params, ["provider", "amap_key", "amap_security_code"])
         )}

      {:error, :forbidden} ->
        {:noreply, socket |> put_flash(:error, "需要管理员权限") |> redirect(to: ~p"/dashboard")}
    end
  end

  def handle_event(
        "change",
        %{"global_settings" => _},
        %{assigns: %{refreshing_addresses?: true}} = socket
      ),
      do: {:noreply, socket}

  def handle_event(
        "change",
        %{"global_settings" => %{"ui" => ui}},
        %{assigns: %{locale: locale}} = socket
      )
      when is_binary(ui) and ui != locale do
    if Enum.any?(supported_ui_languages(), fn {_, language} -> to_string(language) == ui end) do
      params =
        if socket.assigns.car, do: [locale: ui, car: socket.assigns.car], else: [locale: ui]

      {:noreply, redirect(socket, to: settings_path(socket, params))}
    else
      {:noreply, put_flash(socket, :error, "请选择可用的界面语言")}
    end
  end

  def handle_event("change", %{"global_settings" => params}, socket) when is_map(params) do
    original = socket.assigns.global_settings.original
    socket = assign(socket, refresh_error: nil, saved: nil)

    # LiveView submits every enabled field. Only a changed address language
    # requires the background geocoder and a temporary form lock.
    if is_binary(params["language"]) and params["language"] != original.language do
      {:noreply,
       socket
       |> assign(refreshing_addresses?: true)
       |> start_async(:address_language, fn ->
         Settings.update_global_settings(original, params)
       end)}
    else
      {:noreply, apply_settings(socket, Settings.update_global_settings(original, params))}
    end
  end

  def handle_event("change", params, %{assigns: %{car_settings: settings, car: id}} = socket) do
    # A delayed change from the previous car must not touch the new car.
    with %{original: original} <- settings[id],
         values when is_map(values) <- params["car_settings_#{id}"] do
      case Settings.update_car_settings(original, values) do
        {:error, changeset} ->
          {:noreply,
           assign(socket, car_settings: put_in(settings, [id, :changeset], changeset), saved: nil)}

        {:ok, updated} ->
          row = %{original: updated, changeset: Settings.change_car_settings(updated)}
          {:noreply, assign(socket, car_settings: Map.put(settings, id, row), saved: {:car, id})}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("sign_out", _params, socket) do
    case Api.sign_out() do
      result when result in [:ok, {:error, :not_signed_in}] ->
        {:noreply, redirect(socket, to: Routes.dashboard_path(socket, :home))}

      _ ->
        {:noreply, put_flash(socket, :error, "暂时无法断开采集器连接，请重试。")}
    end
  end

  def handle_event("check_repository_update", _params, socket) do
    :ok = Updater.check_repository(self())

    {:noreply, assign(socket, repository_check: :checking)}
  end

  @impl true
  def handle_async(:address_language, {:ok, result}, socket),
    do: {:noreply, apply_settings(assign(socket, refreshing_addresses?: false), result)}

  def handle_async(:address_language, {:exit, _reason}, socket),
    do:
      {:noreply,
       apply_settings(assign(socket, refreshing_addresses?: false), {:error, :unavailable})}

  @impl true
  def handle_info({:repository_update_check, result}, socket) do
    {:noreply, assign(socket, repository_check: result)}
  end

  def handle_info(msg, socket) do
    Logger.debug("Unexpected message: #{inspect(msg, pretty: true)}")
    {:noreply, socket}
  end

  defp apply_settings(socket, {:ok, updated}),
    do: assign(socket, global_settings: prepare(updated), refresh_error: nil, saved: :global)

  defp apply_settings(socket, {:error, %Ecto.Changeset{} = changeset}),
    do: assign(socket, :global_settings, %{socket.assigns.global_settings | changeset: changeset})

  defp apply_settings(socket, {:error, _reason}) do
    assign(socket,
      refresh_error:
        gettext("There was a problem retrieving data from OpenStreetMap. Please try again later.")
    )
  end

  # Private

  @language_tags (GlobalSettings.supported_languages() ++
                    [
                      {"Norwegian", "nb"},
                      {"Chinese (simplified)", "zh_Hans"},
                      {"Chinese (traditional)", "zh_Hant"}
                    ])
                 |> Enum.map(fn {key, val} -> {val, key} end)
                 |> Enum.into(%{})

  @supported_ui_languages TeslaMateWeb.Cldr.known_locale_names()
                          |> Enum.reject(&(&1 in [:zh]))
                          |> Enum.map(&String.replace(to_string(&1), "-", "_"))
                          |> Enum.map(&{Map.get(@language_tags, &1, &1), &1})
                          |> Enum.sort_by(&elem(&1, 0))

  @language_names_zh_hans %{
    "Albanian" => "阿尔巴尼亚语",
    "Arabic" => "阿拉伯语",
    "Armenian" => "亚美尼亚语",
    "Azerbaijani" => "阿塞拜疆语",
    "Belarusian" => "白俄罗斯语",
    "Bosnian" => "波斯尼亚语",
    "Breton" => "布列塔尼语",
    "Bulgarian" => "保加利亚语",
    "Catalan" => "加泰罗尼亚语",
    "Chinese" => "中文",
    "Chinese (simplified)" => "简体中文",
    "Chinese (traditional)" => "繁体中文",
    "Croatian" => "克罗地亚语",
    "Czech" => "捷克语",
    "Danish" => "丹麦语",
    "Dutch" => "荷兰语",
    "English" => "英语",
    "Estonian" => "爱沙尼亚语",
    "Finnish" => "芬兰语",
    "French" => "法语",
    "Georgian" => "格鲁吉亚语",
    "German" => "德语",
    "Greek" => "希腊语",
    "Hebrew" => "希伯来语",
    "Hungarian" => "匈牙利语",
    "Icelandic" => "冰岛语",
    "Irish" => "爱尔兰语",
    "Italian" => "意大利语",
    "Japanese" => "日语",
    "Japanese (Kana)" => "日语（假名）",
    "Japanese (Latin)" => "日语（拉丁字母）",
    "Kannada" => "卡纳达语",
    "Kazakh" => "哈萨克语",
    "Korean" => "韩语",
    "Korean (Latin)" => "韩语（拉丁字母）",
    "Latin" => "拉丁语",
    "Latvian" => "拉脱维亚语",
    "Lithuanian" => "立陶宛语",
    "Luxembourgish" => "卢森堡语",
    "Macedonian" => "马其顿语",
    "Maltese" => "马耳他语",
    "Norwegian" => "挪威语",
    "Polish" => "波兰语",
    "Portuguese" => "葡萄牙语",
    "Romania" => "罗马尼亚语",
    "Romansh" => "罗曼什语",
    "Russian" => "俄语",
    "Scottish Gaelic" => "苏格兰盖尔语",
    "Serbian (Cyrillic)" => "塞尔维亚语（西里尔字母）",
    "Serbian (Latin)" => "塞尔维亚语（拉丁字母）",
    "Slovak" => "斯洛伐克语",
    "Slovene" => "斯洛文尼亚语",
    "Spanish" => "西班牙语",
    "Swedish" => "瑞典语",
    "Thai" => "泰语",
    "Turkish" => "土耳其语",
    "Ukrainian" => "乌克兰语",
    "Welsh" => "威尔士语",
    "Western Frisian" => "西弗里西亚语"
  }

  defp supported_ui_languages, do: localize_language_options(@supported_ui_languages)

  defp supported_address_languages do
    GlobalSettings.supported_languages()
    |> localize_language_options()
  end

  defp localize_language_options(options) do
    if Gettext.get_locale() == "zh_Hans" do
      Enum.map(options, fn {name, locale} ->
        {Map.get(@language_names_zh_hans, name, name), locale}
      end)
    else
      options
    end
  end

  # Preserve custom intervals saved by older installations if unrelated
  # fields in this auto-saving form change.
  defp sleep_options(form, field, allowed) do
    value = Ecto.Changeset.get_field(form.source, field)

    allowed
    |> then(fn options ->
      if is_integer(value) and value > 0, do: [value | options], else: options
    end)
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.map(&{"#{&1} #{gettext("min")}", &1})
  end

  defp addresses_migrated? do
    alias TeslaMate.Log.{Drive, ChargingProcess}
    import Ecto.Query

    missing_drives =
      from d in Drive,
        where:
          (is_nil(d.start_address_id) or is_nil(d.end_address_id)) and
            not is_nil(d.start_position_id) and not is_nil(d.end_position_id)

    missing_charges =
      from c in ChargingProcess, where: is_nil(c.address_id) and not is_nil(c.position_id)

    not Repo.exists?(missing_drives) and not Repo.exists?(missing_charges)
  end

  defp settings_path(%{assigns: %{live_action: :admin}}, params),
    do: ~p"/admin/settings?#{params}"

  defp settings_path(_, params), do: ~p"/settings?#{params}"

  defp add_params(socket, params),
    do: push_patch(socket, to: settings_path(socket, params), replace: true)

  defp prepare(%GlobalSettings{} = settings) do
    %{original: settings, changeset: Settings.change_global_settings(settings)}
  end

  defp prepare(settings) do
    for %CarSettings{car: %{id: id}} = s <- settings, into: %{} do
      {id, %{original: s, changeset: Settings.change_car_settings(s)}}
    end
  end

  defp confirmation_options(default, override) do
    choices = [60, 90, 120, 180, 240, 300, 600]
    choices = if override in 1..600, do: Enum.sort(Enum.uniq([override | choices])), else: choices

    [{"跟随全局（#{default} 秒）", ""}] ++
      Enum.map(choices, &{"持续在线 #{&1} 秒", &1}) ++ [{"不等待（增加唤醒风险）", 0}]
  end
end
