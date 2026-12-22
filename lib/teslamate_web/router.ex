defmodule TeslaMateWeb.Router do
  use TeslaMateWeb, :router

  import TeslaMateWeb.UserAuth,
    only: [
      fetch_current_user: 2,
      redirect_if_authenticated: 2,
      require_admin: 2,
      require_authenticated_user: 2
    ]

  alias TeslaMate.Settings

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug TeslaMateWeb.Plugs.ClientIP
    plug :fetch_live_flash

    plug Cldr.Plug.AcceptLanguage,
      cldr_backend: TeslaMateWeb.Cldr,
      no_match_log_level: :debug

    plug Cldr.Plug.PutLocale,
      apps: [:cldr, :gettext],
      from: [:query, :session, :accept_language],
      default: {TeslaMateWeb.Plugs.PutSession, :default_locale},
      gettext: TeslaMateWeb.Gettext,
      cldr: TeslaMateWeb.Cldr

    plug TeslaMateWeb.Plugs.PutSession
    plug :put_root_layout, {TeslaMateWeb.LayoutView, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug TeslaMateWeb.Plugs.SecurityHeaders
    plug :fetch_settings
    plug :fetch_current_user
  end

  pipeline :api do
    plug :accepts, ["json"]
    plug :fetch_session
    plug TeslaMateWeb.Plugs.ClientIP
    plug :fetch_current_user
  end

  pipeline :portal_preview do
    plug :accepts, ["html"]
    plug :put_secure_browser_headers
  end

  scope "/", TeslaMateWeb do
    pipe_through [:portal_preview]
    get "/preview/:page", PortalPreviewController, :show
  end

  pipeline :map_api do
    plug :fetch_session
    plug :fetch_current_user
  end

  scope "/", TeslaMateWeb do
    pipe_through [:map_api]
    get "/maps/config", MapController, :config
    get "/_AMapService/*path", MapController, :proxy
  end

  pipeline :redirect_authenticated_users do
    plug :redirect_if_authenticated
  end

  pipeline :authenticated_user do
    plug :require_authenticated_user
  end

  pipeline :platform_admin do
    plug :require_admin
  end

  pipeline :api_gate do
    plug TeslaMateWeb.Plugs.ApiGate
  end

  pipeline :api_origin_check do
    plug TeslaMateWeb.Plugs.ApiOriginCheck
    plug :protect_from_forgery
  end

  scope "/", TeslaMateWeb do
    pipe_through [:browser]
    get "/", PortalController, :index
  end

  scope "/", TeslaMateWeb do
    pipe_through [:browser, :redirect_authenticated_users]

    get "/sign_in", UserSessionController, :new
    post "/sign_in", UserSessionController, :create
    get "/sign_in/verify", UserSessionController, :verify
    post "/sign_in/verify", UserSessionController, :verify_code
    get "/register", UserRegistrationController, :new
    post "/register", UserRegistrationController, :create
  end

  scope "/", TeslaMateWeb do
    pipe_through [:browser, :authenticated_user]

    delete "/sign_out", UserSessionController, :delete
    get "/account", UserSettingsController, :edit
    post "/account/deletion", UserSettingsController, :request_deletion
    put "/account/profile", UserSettingsController, :update_profile
    put "/account/password", UserSettingsController, :update_password
    post "/account/2fa/setup", UserSettingsController, :begin_two_factor
    post "/account/2fa/confirm", UserSettingsController, :enable_two_factor
    post "/account/2fa/recovery-codes", UserSettingsController, :recovery_codes
    delete "/account/2fa", UserSettingsController, :disable_two_factor
    delete "/account/devices/others", UserSettingsController, :revoke_other_devices
    delete "/account/devices/:id", UserSettingsController, :revoke_device
    get "/tesla-account", TeslaFleetController, :index
    post "/tesla-account/check", TeslaFleetController, :check
    post "/tesla-account/configure", TeslaFleetController, :configure
    delete "/tesla-account", TeslaFleetController, :disconnect
    post "/tesla-account/invoice", TeslaFleetController, :invoice
    get "/exports/trips.csv", HistoryController, :trips
    get "/exports/charging.csv", HistoryController, :charging
    get "/drive/:id/gpx", DriveController, :gpx

    live_session :platform,
      on_mount: [
        {TeslaMateWeb.InitAssigns, :locale},
        {TeslaMateWeb.UserAuth, :ensure_authenticated}
      ] do
      live "/dashboard", DashboardLive.Home, :home, as: :dashboard
      live "/signals", DashboardLive.Signals, :signals, as: :dashboard
      live "/controls", DashboardLive.Controls, :controls, as: :dashboard
      live "/garage", DashboardLive.Garage, :garage, as: :dashboard
      live "/journey", DashboardLive.Journey, :journey, as: :dashboard
      live "/driving", DashboardLive.Driving, :driving, as: :dashboard
      live "/trips", DashboardLive.Trips, :trips, as: :dashboard
      live "/trips/:id", DashboardLive.Trip, :trip, as: :dashboard
      live "/battery", DashboardLive.Battery, :battery, as: :dashboard
      live "/tires", DashboardLive.Battery, :tires, as: :dashboard
      live "/charging", DashboardLive.Charging, :charging, as: :dashboard
      live "/charging/:id", DashboardLive.Charge, :charge, as: :dashboard
      live "/charging/:id/cost", ChargeLive.Cost, :bill
      live "/analysis", DashboardLive.Analysis, :analysis, as: :dashboard
      live "/calendar", DashboardLive.Calendar, :calendar, as: :dashboard
      live "/sleep", DashboardLive.Sleep, :sleep, as: :dashboard
      live "/vehicles", VehicleLive.Index
      live "/geo-fences", GeoFenceLive.Index
      live "/geo-fences/new", GeoFenceLive.Form
      live "/geo-fences/:id/edit", GeoFenceLive.Form
    end
  end

  scope "/", TeslaMateWeb do
    get "/.well-known/appspecific/com.tesla.3p.public-key.pem", TeslaFleetController, :public_key
  end

  scope "/auth/tesla", TeslaMateWeb do
    pipe_through [:browser]
    get "/callback", TeslaFleetController, :callback
  end

  scope "/auth/tesla", TeslaMateWeb do
    pipe_through [:browser, :authenticated_user]
    get "/start", TeslaFleetController, :start
    post "/start", TeslaFleetController, :start
  end

  scope "/admin", TeslaMateWeb do
    pipe_through [:browser, :authenticated_user, :platform_admin]

    # Keep legacy operational pages available to administrators while the
    # end-user UI is fully served by the unified platform above.
    post "/captcha", CaptchaSettingsController, :create
    post "/captcha/verify", CaptchaSettingsController, :verify

    get "/collector", CarController, :index
    get "/tesla-account/fleet", TeslaFleetController, :index
    post "/tesla-account/fleet/check", TeslaFleetController, :check
    post "/tesla-account/fleet/configure", TeslaFleetController, :configure

    live_session :platform_admin,
      on_mount: [
        {TeslaMateWeb.InitAssigns, :locale},
        {TeslaMateWeb.UserAuth, :ensure_admin}
      ] do
      live "/users", AdminLive.Users
      live "/tesla-account", SignInLive.Index
      live "/settings", SettingsLive.Index, :admin
      live "/geo-fences", GeoFenceLive.Index, :admin
      live "/geo-fences/new", GeoFenceLive.Form, :admin_new
      live "/geo-fences/:id/edit", GeoFenceLive.Form, :admin_edit
      live "/charge-cost/:id", ChargeLive.Cost, :admin
      live "/import", ImportLive.Index, :admin
    end
  end

  # Keep the established operational URLs working after an upgrade. They are
  # still guarded by both the HTTP admin plug and a LiveView admin recheck.
  scope "/", TeslaMateWeb do
    pipe_through [:browser, :authenticated_user, :platform_admin]

    live_session :platform_admin_compat,
      on_mount: [
        {TeslaMateWeb.InitAssigns, :locale},
        {TeslaMateWeb.UserAuth, :ensure_admin}
      ] do
      live "/settings", SettingsLive.Index
      live "/charge-cost/:id", ChargeLive.Cost
      live "/import", ImportLive.Index
    end
  end

  scope "/api", TeslaMateWeb do
    pipe_through [:api, :api_gate, :api_origin_check]

    put "/car/:id/logging/resume", CarController, :resume_logging
    put "/car/:id/logging/suspend", CarController, :suspend_logging
  end

  def fetch_settings(conn, _opts) do
    settings = Settings.get_global_settings!()

    conn
    |> assign(:settings, settings)
    |> put_session(:settings, settings)
  end
end
