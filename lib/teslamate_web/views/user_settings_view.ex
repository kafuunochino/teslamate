defmodule TeslaMateWeb.UserSettingsView do
  use TeslaMateWeb, :view
  import Phoenix.Component, only: [form: 1, sigil_H: 2]

  def authenticator_qr_data_uri(email, key) do
    issuer = "特友会"
    label = URI.encode(issuer <> ":" <> email, &URI.char_unreserved?/1)

    query =
      URI.encode_query(
        [secret: key, issuer: issuer, algorithm: "SHA1", digits: 6, period: 30],
        :rfc3986
      )

    image =
      ("otpauth://totp/" <> label <> "?" <> query)
      |> EQRCode.encode(:m)
      |> EQRCode.png(width: 480)
      |> Base.encode64()

    "data:image/png;base64," <> image
  end

  def session_device(assigns) do
    ~H"""
    <article class="session-device">
      <div class="session-device__info">
        <h3>
          <i class="mdi mdi-monitor-cellphone" aria-hidden="true"></i> <%= device_label(
            @session.user_agent
          ) %>
          <span :if={@session.current?} class="manage-status is-good">当前设备</span>
        </h3>
        <dl>
          <div>
            <dt>登录时间</dt>
            <dd><%= date_time(@session.inserted_at) %></dd>
          </div>
          <div>
            <dt>最近活动</dt>
            <dd><%= date_time(@session.last_seen_at) %></dd>
          </div>
          <div>
            <dt>到期时间</dt>
            <dd><%= date_time(@session.expires_at) %></dd>
          </div>
          <div>
            <dt>IP</dt>
            <dd><%= @session.ip_address || "旧会话未记录" %></dd>
          </div>
        </dl>
      </div>
      <.form for={%{}} action={"/account/devices/" <> to_string(@session.id)} method="delete">
        <button
          class="button is-danger is-light"
          type="submit"
          data-confirm={if @session.current?, do: "确认退出当前设备？", else: "确认结束这个登录会话？"}
        >
          <%= if @session.current?, do: "登出当前设备", else: "强制登出" %>
        </button>
      </.form>
    </article>
    """
  end

  def device_label(nil), do: "已有登录设备"

  def device_label(agent) when is_binary(agent) do
    platform =
      cond do
        String.contains?(agent, "Tesla") -> "Tesla 车机"
        String.contains?(agent, "Android") -> "Android"
        String.contains?(agent, ["iPhone", "iPad"]) -> "iOS / iPadOS"
        String.contains?(agent, "Windows") -> "Windows"
        String.contains?(agent, "Macintosh") -> "macOS"
        String.contains?(agent, "Linux") -> "Linux"
        true -> "浏览器"
      end

    browser =
      cond do
        String.contains?(agent, ["Edg/", "EdgA/"]) -> "Edge"
        String.contains?(agent, ["Chrome/", "CriOS/"]) -> "Chrome"
        String.contains?(agent, ["Firefox/", "FxiOS/"]) -> "Firefox"
        String.contains?(agent, "Safari/") -> "Safari"
        true -> "未知浏览器"
      end

    platform <> " · " <> browser
  end
end
