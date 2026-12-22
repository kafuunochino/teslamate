defmodule TeslaMateWeb.FleetOperationsTest do
  use TeslaMateWeb.ConnCase, async: false
  alias TeslaMate.{Accounts, Repo, TeslaFleet, Fleet}

  alias TeslaMate.TeslaFleet.{
    Activity,
    Arguments,
    Audit,
    Catalog,
    Cells,
    Invoice,
    Operations,
    Readings,
    Scopes,
    Signals
  }

  @moduletag platform_role: :member
  @vin "LRW3E7EK9MC123456"
  @api "https://fleet-api.prd.cn.vn.cloud.tesla.cn/api/1/vehicles/"
  @proxy "https://fleet-proxy:4443/api/1/vehicles/"
  @scope "openid vehicle_device_data vehicle_cmds vehicle_charging_cmds vehicle_location"
  @yes %{"confirmed" => "yes"}

  setup %{conn: conn, current_user: user} do
    start_supervised!(TeslaMate.Vault)

    prev =
      for key <- [
            :tesla_fleet_config,
            :tesla_fleet_http,
            :activity_only,
            :passive_default,
            :smart_capture
          ],
          do: {key, Application.fetch_env(:teslamate, key)}

    on_exit(fn ->
      for {key, old} <- prev do
        case old do
          {:ok, v} -> Application.put_env(:teslamate, key, v)
          :error -> Application.delete_env(:teslamate, key)
        end
      end
    end)

    Application.put_env(:teslamate, :activity_only, true)
    Application.put_env(:teslamate, :passive_default, true)

    Application.put_env(:teslamate, :tesla_fleet_config, %{
      "client_id" => "mock",
      "client_secret" => "mock-only",
      "region" => "cn",
      "origin" => "https://example.com",
      "proxy_url" => "https://fleet-proxy:4443"
    })

    Application.put_env(:teslamate, :tesla_fleet_http, fn
      :post, "https://auth.tesla.cn/oauth2/v3/token", _, _ ->
        {:ok,
         %{
           "access_token" => "mock-access",
           "refresh_token" => "mock-refresh",
           "expires_in" => 3600,
           "scope" => @scope
         }}

      :get, "https://fleet-api.prd.cn.vn.cloud.tesla.cn/api/1/vehicles", _, _ ->
        {:ok,
         %{
           "response" => [
             %{"vin" => @vin, "id" => 300, "vehicle_id" => 301, "display_name" => "Frost"}
           ]
         }}
    end)

    token = Plug.Conn.get_session(conn, :user_session_token)
    assert {:ok, _} = TeslaFleet.connect("mock-code", user, token)
    [car] = Accounts.list_accessible_cars(user) |> Repo.preload(:settings)
    stub()
    %{user: user, token: token, car: car}
  end

  defp stub(state \\ "online") do
    owner = self()

    Application.put_env(:teslamate, :tesla_fleet_http, fn method, url, _, body ->
      send(owner, {:outgoing, method, url, body})

      case {method, url} do
        {:get, @api <> @vin} ->
          {:ok, %{"response" => %{"vin" => @vin, "state" => state}}}

        {:post, @api <> "fleet_status"} ->
          {:ok,
           %{
             "response" => %{
               "key_paired_vins" => [@vin],
               "vehicle_info" => %{@vin => %{"vehicle_command_protocol_required" => true}}
             }
           }}

        {:post, @api <> @vin <> "/wake_up"} ->
          {:ok, %{"response" => %{"vin" => @vin, "state" => "online"}}}

        {:post, @proxy <> @vin <> "/command/door_lock"} ->
          {:ok, %{"response" => %{"result" => true, "extra" => "must not render"}}}

        {:get, "https://fleet-api.prd.cn.vn.cloud.tesla.cn/api/1/dx/charging/invoice/test-file"} ->
          {:ok, "%PDF-sample"}

        _ ->
          {:error, :unexpected_call}
      end
    end)
  end

  defp ticket(ctx, id) do
    assert {:ok, intent} = Operations.issue(ctx.user, ctx.token, ctx.car.id, id)
    intent
  end

  defp submit(ctx, id, intent, args \\ %{}, proof \\ @yes) do
    Operations.submit(ctx.token, ctx.car.id, id, intent, args, proof)
  end

  test "opening dashboards, navigating to a control and refreshing only read local data", ctx do
    refute ctx.car.settings.enabled

    for path <- ~w(/dashboard /signals /journey /garage /sleep /battery /driving) do
      {:ok, view, _} = live(ctx.conn, path <> "?car=#{ctx.car.id}")
      render_hook(view, "visibility", %{"visible" => true})
    end

    {:ok, view, _} = live(ctx.conn, "/controls?car=#{ctx.car.id}&action=door_lock")
    assert has_element?(view, "#command-door_lock")
    assert has_element?(view, "#command-label", "锁车")
    assert view |> element("#command-sheet header button") |> render_click()
    refute has_element?(view, "#command-sheet")
    view |> element("#command-search") |> render_change(%{"q" => "空调"})
    assert has_element?(view, "#op-auto_conditioning_start")
    refute_received {:outgoing, _, _, _}
  end

  test "camera search gives mainland guidance without sending a request", ctx do
    Repo.update!(Ecto.Changeset.change(ctx.car, model: "Y"))
    {:ok, view, _} = live(ctx.conn, "/controls?car=#{ctx.car.id}&group=security")
    assert has_element?(view, "#camera-guide", "中国大陆暂不支持手机远程实时看车")
    assert has_element?(view, "#camera-guide a[href*='tesla.cn/ownersmanual/modely/']")
    refute has_element?(view, "#camera-guide", "允许手机查看")
    view |> element("#command-search") |> render_change(%{"q" => "摄像头"})
    assert has_element?(view, "#camera-guide", "事件录像")
    refute has_element?(view, ".empty-inline", "未找到功能")
    view |> element("#camera-guide button") |> render_click()
    assert has_element?(view, "#command-set_sentry_mode")
    refute_received {:outgoing, _, _, _}
  end

  test "other regions see the conditional official app guide", ctx do
    cfg = Application.fetch_env!(:teslamate, :tesla_fleet_config)
    Application.put_env(:teslamate, :tesla_fleet_config, Map.put(cfg, "region", "na"))
    {:ok, view, _} = live(ctx.conn, "/controls?car=#{ctx.car.id}")
    assert has_element?(view, "#camera-guide", "仅在支持的地区和车型")
    refute has_element?(view, "#camera-guide", "中国大陆")
    refute_received {:outgoing, _, _, _}
  end

  test "the LiveView form sends a signed request once and replaces the form with a receipt",
       ctx do
    {:ok, view, _} = live(ctx.conn, "/controls?car=#{ctx.car.id}&action=door_lock")
    refute_received {:outgoing, _, _, _}
    view |> form("#command-door_lock", %{"verification" => @yes}) |> render_submit()
    assert render_async(view) =~ "Tesla 已受理"
    refute has_element?(view, "#command-door_lock")
    assert_received {:outgoing, :get, @api <> @vin, nil}
    assert_received {:outgoing, :post, @api <> "fleet_status", _}
    assert_received {:outgoing, :post, @proxy <> @vin <> "/command/door_lock", "{}"}
    refute_received {:outgoing, _, _, _}
  end

  test "one explicit confirmation sends one signed command and cannot be replayed", ctx do
    intent = ticket(ctx, "door_lock")
    assert {:error, :confirmation_required} = submit(ctx, "door_lock", intent, %{}, %{})
    assert {:error, :invalid_intent} = submit(ctx, "door_unlock", intent)
    assert {:error, :invalid_arguments} = submit(ctx, "door_lock", intent, %{"vin" => "other"})
    refute_received {:outgoing, _, _, _}
    assert {:ok, %{"result" => true} = result} = submit(ctx, "door_lock", intent)
    refute Map.has_key?(result, "extra")
    assert_received {:outgoing, :get, @api <> @vin, nil}
    assert_received {:outgoing, :post, @api <> "fleet_status", _}
    assert_received {:outgoing, :post, @proxy <> @vin <> "/command/door_lock", "{}"}
    assert {:error, :already_sent} = submit(ctx, "door_lock", intent)
    assert {:error, :cooldown} = submit(ctx, "door_lock", ticket(ctx, "door_lock"))
    refute_received {:outgoing, _, _, _}
    assert [%{state: "ok", id: "door_lock"}] = Audit.recent(ctx.user.id, ctx.car.id)
  end

  test "asleep means no pairing probe, state query, signing, automatic wake or retry", ctx do
    stub("asleep")
    assert {:error, :asleep} = submit(ctx, "door_lock", ticket(ctx, "door_lock"))

    assert {:error, :asleep} =
             submit(ctx, "vehicle_data", ticket(ctx, "vehicle_data"), %{"sections" => "normal"})

    assert_received {:outgoing, :get, @api <> @vin, nil}
    assert_received {:outgoing, :get, @api <> @vin, nil}
    refute_received {:outgoing, _, _, _}
  end

  test "only explicit, logged wake can call wake_up, with no chained retrieval", ctx do
    stub("asleep")
    assert {:error, :verification_required} = submit(ctx, "wake_up", ticket(ctx, "wake_up"))
    refute_received {:outgoing, _, _, _}
    secret = "Local-test-verification-012!"

    ctx.user
    |> Ecto.Changeset.change(password_hash: Accounts.Password.hash(secret))
    |> Repo.update!()

    proof = Map.put(@yes, "password", secret)

    assert {:ok, %{"state" => "online"}} =
             submit(ctx, "wake_up", ticket(ctx, "wake_up"), %{}, proof)

    assert_received {:outgoing, :post, @api <> @vin <> "/wake_up", "{}"}
    refute_received {:outgoing, _, _, _}

    assert [%{kind: "wake_up"}] =
             Activity.timeline(ctx.car.id, DateTime.add(DateTime.utc_now(), -30))

    assert {:error, :cooldown} = submit(ctx, "wake_up", ticket(ctx, "wake_up"), %{}, proof)
  end

  test "the administrative role is not vehicle ownership and sensitive commands require a separate proof",
       ctx do
    admin = TeslaMate.AccountFixtures.system_admin()
    {:ok, session} = Accounts.create_session(admin)
    assert {:error, _} = Operations.issue(admin, session, ctx.car.id, "door_lock")

    assert {:error, :verification_required} =
             submit(ctx, "door_unlock", ticket(ctx, "door_unlock"))

    assert {:error, :confirmation_required} =
             submit(ctx, "erase_user_data", ticket(ctx, "erase_user_data"))

    assert {:error, :scope_missing} = Operations.issue(ctx.user, ctx.token, nil, "me")
    intent = ticket(ctx, "door_lock")
    Accounts.delete_session(ctx.token)
    assert {:error, :invalid_intent} = submit(ctx, "door_lock", intent)
    refute_received {:outgoing, _, _, _}
  end

  test "short-lived invoices only download for the same session and vehicle", ctx do
    data = %{
      "data" => [
        %{
          "vin" => @vin,
          "invoices" => [%{"contentId" => "test-file"}, %{"contentId" => "../other"}]
        },
        %{"vin" => "other", "invoices" => [%{"contentId" => "foreign"}]}
      ]
    }

    assert [%{proof: signed}] = Invoice.links(data, ctx.user, ctx.token, ctx.car)
    assert {:error, :invalid_invoice} = Invoice.fetch(ctx.user, "other", signed)
    assert {:error, :invalid_invoice} = Invoice.fetch(ctx.user, ctx.token, "test-file")
    refute_received {:outgoing, _, _, _}
    assert {:ok, "%PDF-sample"} = Invoice.fetch(ctx.user, ctx.token, signed)
  end

  test "passive and expired windows do not query; offline status ends an allowed window without detail",
       ctx do
    now = DateTime.utc_now()
    stub("offline")
    assert {:error, _} = TeslaFleet.active_snapshot(ctx.car, DateTime.add(now, 30))
    update_enabled(ctx.car)
    assert {:error, _} = TeslaFleet.active_snapshot(ctx.car, DateTime.add(now, -1))
    refute_received {:outgoing, _, _, _}
    assert {:error, :resting} = TeslaFleet.active_snapshot(ctx.car, DateTime.add(now, 30))
    assert_received {:outgoing, :get, @api <> @vin, nil}
    refute_received {:outgoing, _, _, _}
  end

  test "event-only collector starts silent and reacts to a new active report without waking the car",
       ctx do
    stub("asleep")
    car = update_enabled(ctx.car)
    pid = start_supervised!({TeslaMate.Vehicles.Vehicle, car: car, name: :fleet_window_test})
    refute_receive {:outgoing, _, _, _}, 100
    assert :ok = ingest("PackCurrent", 0)
    assert :ok = ingest("BMSState", "BMSStateStandby")
    assert :ok = ingest("Locked", false)
    refute_receive {:outgoing, _, _, _}, 100
    # A standby report wins ties with signals in the same second.
    assert :ok = ingest("BMSState", "BMSStateDrive", DateTime.add(DateTime.utc_now(), 1))
    assert_receive {:outgoing, :get, @api <> @vin, nil}, 2000
    refute_receive {:outgoing, _, _, _}, 100
    assert {:start, %{window: %{deadline: nil}}} = :sys.get_state(pid)

    assert "capture_offline" in Enum.map(
             Activity.timeline(car.id, DateTime.add(DateTime.utc_now(), -10)),
             & &1.kind
           )
  end

  test "disconnect during a slow status check cancels the task before it can request details",
       ctx do
    car = update_enabled(ctx.car)
    owner = self()

    Application.put_env(:teslamate, :tesla_fleet_http, fn
      :get, @api <> @vin, _, nil ->
        send(owner, {:checking, self()})

        receive do
          :continue -> {:ok, %{"response" => %{"vin" => @vin, "state" => "online"}}}
        after
          4000 -> {:error, :timeout}
        end

      _, path, _, _ ->
        send(owner, {:unexpected_request, path})
        {:error, :unexpected_call}
    end)

    pid = start_supervised!({TeslaMate.Vehicles.Vehicle, car: car, name: :fleet_disconnect_test})
    assert :ok = ingest("BMSState", "BMSStateDrive")
    assert_receive {:checking, task}, 1500
    ref = Process.monitor(task)
    stamp = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    assert :ok =
             Activity.ingest(
               @vin,
               Jason.encode!(%{"Status" => "DISCONNECTED", "CreatedAt" => stamp})
             )

    assert_receive {:DOWN, ^ref, :process, ^task, _}, 1500
    assert {:start, %{task: nil, window: %{deadline: nil}}} = :sys.get_state(pid)
    refute_receive {:unexpected_request, _}, 50
    events = Activity.timeline(car.id, DateTime.add(DateTime.utc_now(), -10))
    assert Enum.any?(events, &(&1.kind == "capture_offline"))
  end

  test "a parked snapshot in an open recording window starts one tail; standby closes it", ctx do
    car = update_enabled(ctx.car)
    owner = self()

    Application.put_env(:teslamate, :tesla_fleet_http, fn
      :get, @api <> @vin, _, nil ->
        send(owner, :check_status)
        {:ok, %{"response" => %{"vin" => @vin, "state" => "online"}}}

      :get, @api <> @vin <> "/vehicle_data?" <> _, _, nil ->
        send(owner, :detail)
        ts = System.system_time(:millisecond)

        {:ok,
         %{
           "response" => %{
             "id" => 300,
             "vehicle_id" => 301,
             "vin" => @vin,
             "state" => "online",
             "vehicle_config" => %{"car_type" => "model3", "timestamp" => ts},
             "vehicle_state" => %{
               "timestamp" => ts,
               "car_version" => "2026.32 0000",
               "locked" => true
             },
             "drive_state" => %{
               "timestamp" => ts,
               "latitude" => 30.2,
               "longitude" => 111.3,
               "shift_state" => "P",
               "speed" => 0
             },
             "climate_state" => %{"timestamp" => ts, "is_preconditioning" => false},
             "charge_state" => %{
               "timestamp" => ts,
               "charging_state" => "Disconnected",
               "battery_level" => 66
             }
           }
         }}

      _, _, _, _ ->
        send(owner, :unexpected_request)
        {:error, :unexpected_call}
    end)

    TeslaMate.Vehicles.Vehicle.subscribe_to_summary(car.id)
    pid = start_supervised!({TeslaMate.Vehicles.Vehicle, car: car, name: :fleet_tail_test})
    assert :ok = ingest("DriverSeatOccupied", true)
    assert_receive :check_status, 1500
    assert_receive :detail, 1500
    assert_receive %TeslaMate.Vehicles.Vehicle.Summary{state: :online}, 2000
    assert {:online, %{window: %{activity: :tail, deadline: deadline}}} = :sys.get_state(pid)
    assert DateTime.diff(deadline, DateTime.utc_now()) in 58..60
    assert :ok = ingest("BMSState", "BMSStateStandby")
    assert {:start, %{task: nil, window: %{deadline: nil}}} = :sys.get_state(pid)
    assert Repo.aggregate(TeslaMate.Log.Position, :count) > 0
    refute_receive :unexpected_request, 50
    refute_receive :detail, 50

    assert Enum.count(
             Activity.timeline(car.id, DateTime.add(DateTime.utc_now(), -10)),
             &(&1.kind == "capture_tail")
           ) == 1
  end

  defp update_enabled(car) do
    car.settings |> Ecto.Changeset.change(enabled: true) |> Repo.update!()
    Repo.preload(car, :settings, force: true)
  end

  defp ingest(field, value, at \\ DateTime.utc_now()) do
    Readings.ingest(
      @vin,
      field,
      Jason.encode!(%{"created_at" => DateTime.to_iso8601(at), "value" => value})
    )
  end

  test "a false first sample, repeated packets and legacy false snapshots are not ends", ctx do
    at = DateTime.add(DateTime.utc_now(), -40)
    assert :ok = ingest("PreconditioningEnabled", false, at)
    assert :ok = ingest("PreconditioningEnabled", false, DateTime.add(at, 5))

    for t <- [at, DateTime.add(at, -1)],
        do: assert(:ok == ingest("PreconditioningEnabled", true, t))

    assert :ok = Activity.record(ctx.car.id, "climate_end", "telemetry", DateTime.add(at, 10))
    overview = Activity.overview(ctx.car.id, at, "climate", 1)
    assert overview.counts == %{"all" => 2, "climate" => 2, "telemetry" => 2}
    assert [legacy, sample] = overview.rows
    assert legacy.kind == "climate_off" and is_nil(legacy.received_at)
    assert sample.kind == "climate_off" and is_nil(sample.after_at)
    assert DateTime.compare(sample.at, at) == :eq
    assert DateTime.after?(sample.received_at, at)
    {:ok, view, _} = live(ctx.conn, "/sleep")
    view |> element("button[phx-value-source=climate]") |> render_click()
    assert has_element?(view, "#evidence-climate-1 [data-event=climate_off]", "预调温处于关闭状态")
    assert has_element?(view, ".climate-evidence", "服务器收到")
    refute has_element?(view, "[data-event=climate_end]")
    refute_received {:outgoing, _, _, _}
  end

  test "bounded changes use the most recent observation and temperature from the first on sample",
       ctx do
    at = DateTime.add(DateTime.utc_now(), -60)
    before = DateTime.add(at, -4)
    last_on = DateTime.add(at, 12, :millisecond)
    off = DateTime.add(at, 25)
    :ok = ingest("PreconditioningEnabled", false, before)
    :ok = ingest("InsideTemp", 12.5, at)
    :ok = ingest("PreconditioningEnabled", true, at)
    :ok = ingest("HvacLeftTemperatureRequest", 22, at)
    :ok = ingest("HvacRightTemperatureRequest", 23, at)
    :ok = ingest("PreconditioningEnabled", true, last_on)
    :ok = ingest("InsideTemp", 35.0, off)
    :ok = ingest("PreconditioningEnabled", false, off)
    [ending, start, _] = Activity.timeline(ctx.car.id, before)
    assert start.label == "预调温开启" and start.after_at == before
    assert ending.kind == "climate_end" and ending.label == "预调温结束"
    assert ending.at == off and ending.after_at == last_on
    assert ending.mode == "推测预热" and ending.evidence =~ "12.5°C"
    assert [^ending] = Activity.overview(ctx.car.id, off, "climate", 1).rows
    {:ok, view, _} = live(ctx.conn, "/sleep")
    assert has_element?(view, "[data-event=climate_end]", "结束区间")
    assert has_element?(view, "[data-event=climate_end]", "推测预热")

    assert has_element?(
             view,
             ~s([data-event=climate_end] time[datetime="#{DateTime.to_iso8601(last_on)}"])
           )

    refute_received {:outgoing, _, _, _}
  end

  test "a reconnect bounds one end by the last on and first off, independent of delivery time",
       ctx do
    id = ctx.car.id
    base = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.add(-90)
    on = DateTime.add(base, 1_000_000, :microsecond)
    last = DateTime.add(on, 18_760, :millisecond)
    off = DateTime.add(last, 12_557, :millisecond)
    received = DateTime.add(off, 5_844, :millisecond)

    :ok = ingest("PreconditioningEnabled", true, on)
    :ok = ingest("InsideTemp", 12, on)
    :ok = ingest("HvacLeftTemperatureRequest", 22, on)
    :ok = ingest("HvacRightTemperatureRequest", 22, on)
    :ok = ingest("PreconditioningEnabled", true, last)
    Activity.signal(id, "PreconditioningEnabled", false, off, received)
    Activity.signal(id, "PreconditioningEnabled", false, DateTime.add(off, 7), DateTime.utc_now())

    # Connectivity packets can arrive later, even after the event was displayed.
    :ok = Activity.record(id, "disconnected", "telemetry", DateTime.add(last, 1))
    assert [%{kind: "climate_off"}] = Activity.overview(id, off, "climate", 1).rows
    :ok = Activity.record(id, "connected", "telemetry", DateTime.add(off, -1))

    assert [ending] = Activity.overview(id, off, "climate", 1).rows
    assert ending.kind == "climate_end" and ending.reconnected?
    assert ending.after_at == last and ending.at == off and ending.received_at == received
    assert ending.observed_at == on and ending.mode == "推测预热"
    assert [^ending] = Activity.timeline(id, base, 1)

    {:ok, view, _} = live(ctx.conn, "/sleep")
    view |> element("button[phx-value-source=climate]") |> render_click()
    assert has_element?(view, "[data-event=climate_end] .climate-reconnect", "跨重连推断")
    assert has_element?(view, ".climate-window", "跨度 12.557 秒")
    assert has_element?(view, ".climate-window", "最后确认开启")
    assert has_element?(view, ".climate-window", "首次确认关闭")
    assert has_element?(view, ".climate-evidence", "比车端采样晚 5.844 秒")
    refute has_element?(view, ".climate-window", "5.844 秒")
    refute_received {:outgoing, _, _, _}
  end

  test "buffered samples narrow an existing end without rewinding the live state", ctx do
    id = ctx.car.id
    base = DateTime.add(DateTime.utc_now(), -120)
    on = DateTime.add(base, 8_975, :millisecond)
    off = DateTime.add(base, 10_125, :millisecond)
    latest = DateTime.add(base, 20)
    :ok = ingest("PreconditioningEnabled", true, base)
    :ok = Activity.record(id, "disconnected", "telemetry", DateTime.add(base, 9))
    :ok = Activity.record(id, "connected", "telemetry", DateTime.add(base, 10))
    :ok = ingest("PreconditioningEnabled", false, latest)
    :ok = ingest("PreconditioningEnabled", false, off)
    :ok = ingest("PreconditioningEnabled", true, on)
    :ok = ingest("PreconditioningEnabled", true, DateTime.add(base, 5))
    :ok = ingest("PreconditioningEnabled", true, off)
    :ok = ingest("PreconditioningEnabled", false, off)

    [repeat, ending, _] = Activity.overview(id, base, "climate", 1).rows
    assert ending.kind == "climate_end" and ending.reconnected?
    assert ending.after_at == on and ending.at == off
    assert repeat.kind == "climate_off" and is_nil(repeat.after_at)

    assert [[%{"value" => false}, current]] =
             Repo.query!(
               "SELECT data, measured_at FROM fleet_readings WHERE car_id=$1 AND field='PreconditioningEnabled'",
               [id]
             ).rows

    assert current == DateTime.to_naive(latest)

    :ok = ingest("PreconditioningEnabled", "invalid", DateTime.add(base, 9_500, :millisecond))
    rows = Activity.overview(id, base, "climate", 1).rows
    refute Enum.any?(rows, &(&1.kind == "climate_end"))
    refute_received {:outgoing, _, _, _}
  end

  test "a reconnect in the delivery second can identify buffered off samples, never time an end",
       ctx do
    id = ctx.car.id
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    delivered = DateTime.add(now, -20)
    received = DateTime.add(delivered, 161_374, :microsecond)
    off = DateTime.add(delivered, -5_682_144, :microsecond)
    on = DateTime.add(off, -2_200)
    :ok = Activity.record(id, "climate", "telemetry", on)
    :ok = Activity.record(id, "disconnected", "telemetry", DateTime.add(on, 6))
    Activity.signal(id, "PreconditioningEnabled", false, off, received)
    :ok = Activity.record(id, "connected", "telemetry", DateTime.add(delivered, 1))
    assert [%{kind: "climate_off"}] = Activity.overview(id, off, "climate", 1).rows
    :ok = Activity.record(id, "connected", "telemetry", delivered)
    :ok = Activity.record(id, "disconnected", "telemetry", delivered)
    assert [ending] = Activity.overview(id, off, "climate", 1).rows
    assert ending.kind == "climate_end" and ending.reconnected?
    assert ending.after_at == on and ending.at == off and ending.received_at == received

    Activity.signal(id, "PreconditioningEnabled", false, now, now)
    assert [repeat] = Activity.overview(id, now, "climate", 1).rows
    assert repeat.kind == "climate_off" and repeat.previous_off_at == off
    assert repeat.note =~ "两次采样均为关闭"
    refute_received {:outgoing, _, _, _}
  end

  test "a long interruption with a reconnect can bound an end even for old snapshots", ctx do
    id = ctx.car.id
    on = DateTime.add(DateTime.utc_now(), -90_000)
    off = DateTime.add(on, 89_000)
    :ok = Activity.record(id, "climate", "telemetry", on)
    :ok = Activity.record(id, "disconnected", "telemetry", DateTime.add(on, 30))
    :ok = Activity.record(id, "connected", "telemetry", off)
    :ok = Activity.record(id, "climate_end", "telemetry", off)
    :ok = Activity.record(id, "connected", "telemetry", DateTime.add(off, 10))
    :ok = Activity.record(id, "climate_end", "telemetry", DateTime.add(off, 20))

    assert [repeat, ending] = Activity.overview(id, off, "climate", 1).rows
    assert ending.reconnected? and ending.kind == "climate_end"
    assert ending.after_at == on and ending.at == off and is_nil(ending.received_at)
    assert ending.note =~ "可能多次"
    assert repeat.kind == "climate_off" and is_nil(repeat.after_at)
    refute repeat.reconnected?
    refute_received {:outgoing, _, _, _}
  end

  test "a more recent on supersedes a late reconnect, including at sub-millisecond precision",
       ctx do
    id = ctx.car.id
    first = DateTime.add(DateTime.utc_now(), -60)
    last = DateTime.add(first, 12)
    off = DateTime.add(last, 347, :microsecond)
    :ok = ingest("PreconditioningEnabled", true, first)
    :ok = ingest("PreconditioningEnabled", true, last)
    :ok = ingest("PreconditioningEnabled", false, off)
    :ok = Activity.record(id, "disconnected", "telemetry", DateTime.add(first, 1))
    :ok = Activity.record(id, "connected", "telemetry", DateTime.add(first, 9))
    assert [ending] = Activity.overview(id, off, "climate", 1).rows
    assert ending.kind == "climate_end" and ending.after_at == last
    refute ending.reconnected?
    {:ok, view, _} = live(ctx.conn, "/sleep")
    assert has_element?(view, ".climate-window", "跨度 0.000347 秒")
    :ok = Activity.record(id, "disconnected", "telemetry", last)
    assert [%{kind: "climate_off", after_at: nil}] = Activity.overview(id, off, "climate", 1).rows
    refute_received {:outgoing, _, _, _}
  end

  test "reconnects never skip an invalid state, invent an onset or reuse an old on", ctx do
    id = ctx.car.id
    base = DateTime.add(DateTime.utc_now(), -600)
    at = &DateTime.add(base, &1)

    for {sec, value} <- [
          {0, "connected"},
          {1, false},
          {2, "disconnected"},
          {3, "connected"},
          {4, true},
          {5, "invalid"},
          {6, "disconnected"},
          {7, "connected"},
          {8, false},
          {9, true},
          {10, "disconnected"},
          {11, "connected"},
          {12, true},
          {13, false},
          {14, true},
          {15, "connected"},
          {16, "disconnected"},
          {17, false}
        ] do
      if value in ["connected", "disconnected"],
        do: Activity.record(id, value, "telemetry", at.(sec)),
        else: ingest("PreconditioningEnabled", value, at.(sec))
    end

    # A different source cannot supply the missing reconnect.
    :ok = Activity.record(id, "connected", "legacy", at.(17))
    rows = Activity.overview(id, base, "climate", 1).rows
    refute Enum.any?(rows, & &1.reconnected?)
    assert [direct] = Enum.filter(rows, &(&1.kind == "climate_end"))
    assert direct.after_at == at.(12) and direct.at == at.(13)
    assert Enum.find(rows, &(&1.at == at.(8))).note =~ "无效"
    assert is_nil(Enum.find(rows, &(&1.at == at.(4))).after_at)
    refute_received {:outgoing, _, _, _}
  end

  test "invalid, stale and late connectivity signals interrupt preconditioning evidence", ctx do
    at = DateTime.add(DateTime.utc_now(), -3000)
    :ok = ingest("PreconditioningEnabled", true, at)
    :ok = ingest("PreconditioningEnabled", false, DateTime.add(at, 601))
    :ok = ingest("PreconditioningEnabled", true, DateTime.add(at, 610))
    :ok = ingest("PreconditioningEnabled", "invalid", DateTime.add(at, 620))
    :ok = ingest("PreconditioningEnabled", false, DateTime.add(at, 630))
    :ok = ingest("PreconditioningEnabled", true, DateTime.add(at, 640))
    :ok = ingest("PreconditioningEnabled", false, DateTime.add(at, 655))
    :ok = Activity.record(ctx.car.id, "disconnected", "telemetry", DateTime.add(at, 650))

    [disconnected, _, invalid, _, _, stale, _] =
      Activity.overview(ctx.car.id, at, "climate", 1).rows

    assert Enum.all?([disconnected, invalid, stale], &(&1.kind == "climate_off"))
    assert disconnected.note =~ "连接"
    assert invalid.note =~ "无效"
    assert stale.note =~ "10 分钟"
    refute_received {:outgoing, _, _, _}
  end

  test "only simultaneous consistent temperature references support a direction estimate", ctx do
    base = DateTime.add(DateTime.utc_now(), -1000)

    for {{inside, left, right, offset, extra, expected}, i} <-
          Enum.with_index([
            {29, 22, 23, 0, [], "推测预冷"},
            {22.5, 20, 24, 0, [], "方向未知"},
            {22, 22.5, 22.5, 0, [], "方向未知"},
            {30, 22, 23, -1, [], "方向未知"},
            {30, 22, 23, 0, [{"HvacPower", "HvacPowerStateOff"}], "方向未知"},
            {5, 22, 23, 0, [{"DefrostForPreconditioning", true}], "出发前除霜"}
          ]) do
      at = DateTime.add(base, i * 30)
      :ok = ingest("PreconditioningEnabled", true, at)
      :ok = ingest("InsideTemp", inside, DateTime.add(at, offset))
      :ok = ingest("HvacLeftTemperatureRequest", left, at)
      :ok = ingest("HvacRightTemperatureRequest", right, at)
      for {field, value} <- extra, do: ingest(field, value, at)
      :ok = ingest("PreconditioningEnabled", false, DateTime.add(at, 15))

      assert [%{kind: "climate_end", mode: ^expected}, %{kind: "climate", mode: ^expected}] =
               Activity.timeline(ctx.car.id, at)
    end

    refute_received {:outgoing, _, _, _}
  end

  test "different timestamps never pair a value with an unrelated brick; history goes grey",
       ctx do
    at = DateTime.utc_now()
    assert :ok = ingest("BrickVoltageMin", 3.70, at)
    assert :ok = ingest("NumBrickVoltageMin", 11, DateTime.add(at, -1))
    assert Cells.report(ctx.car.id).voltage.items == []
    assert :ok = ingest("NumBrickVoltageMin", 13, at)
    assert [%{id: 13, status: :partial}] = Cells.report(ctx.car.id).voltage.items
    assert :ok = ingest("NumBrickVoltageMax", 87, at)
    assert :ok = ingest("BrickVoltageMax", 3.73, at)
    assert :ok = ingest("ModuleTempMax", 55.3, at)
    assert :ok = ingest("NumModuleTempMax", 3, at)
    assert :ok = ingest("ModuleTempMin", 52.1, at)
    assert :ok = ingest("NumModuleTempMin", 1, at)
    cells = Cells.report(ctx.car.id, at)
    assert Enum.map(cells.voltage.items, &{&1.id, &1.status}) == [{13, :yellow}, {87, :yellow}]
    assert cells.voltage.latest.spread == 30
    assert Enum.all?(cells.temperature.items, &(&1.status == :red))

    assert Enum.all?(
             Cells.report(ctx.car.id, DateTime.add(at, 121)).temperature.items,
             &(&1.status == :stale)
           )

    assert :green = Cells.status(:voltage, 3.7, 3.716)
    assert :red = Cells.status(:voltage, 3.7, 3.78)
    assert :partial = Cells.status(:voltage, 3.8, 3.7)
    {:ok, view, _} = live(ctx.conn, "/battery?car=#{ctx.car.id}")
    assert has_element?(view, "#sample-voltage-13[data-tone=yellow]", "3.700 V")
    assert has_element?(view, "#sample-temperature-3[data-tone=red]", "55.3 °C")
  end

  test "signal browser handles real values, zero, stale readings and keeps filtering during refresh",
       ctx do
    assert :ok = ingest("BatteryLevel", 78)
    assert :ok = ingest("VehicleSpeed", 0)
    assert :ok = ingest("Locked", false)
    assert :ok = ingest("RatedRange", 100)
    assert :ignored = ingest("UnknownField", 42)
    snap = Signals.snapshot(ctx.car.id)
    assert snap.locked.value == false
    assert snap.speed.value == 0
    assert snap.rated_battery_range_km.value == 160.93
    {:ok, view, _} = live(ctx.conn, "/signals?car=#{ctx.car.id}")
    assert has_element?(view, "#signal-BatteryLevel", "78")

    view
    |> element("#signal-filter")
    |> render_change(%{"q" => "BatteryLevel", "group" => "", "filter" => "received"})

    refute has_element?(view, "#signal-Locked")
    assert :ok = ingest("BatteryLevel", 77)
    render_hook(view, "refresh", %{})
    assert has_element?(view, "#signal-BatteryLevel", "77")
    refute has_element?(view, "#signal-Locked")
    refute_received {:outgoing, _, _, _}
  end

  test "local garage counts completed trips by Shanghai year and respects car bindings", ctx do
    now = ~U[2026-12-31 16:05:00.000000Z]

    Repo.insert!(%TeslaMate.Log.Drive{
      car_id: ctx.car.id,
      start_date: DateTime.add(now, -120),
      end_date: now,
      duration_min: 2,
      distance: 2.8
    })

    Repo.insert!(%TeslaMate.Log.Drive{car_id: ctx.car.id, start_date: DateTime.add(now, 15)})

    report = TeslaMate.Garage.report(ctx.user, ctx.car.id, "bad")
    assert report.year == 2027
    assert report.records.distance.value == 2.8
    assert [%{month: 1, trips: 1, km: 2.8, sessions: nil}] = report.months

    assert %{car: nil} =
             TeslaMate.Garage.report(TeslaMate.AccountFixtures.member(), ctx.car.id, 2027)

    refute_received {:outgoing, _, _, _}
  end

  test "location readings require a current binding even when an old grant still exists", ctx do
    assert Signals.location_authorized?(@vin)
    assert length(Signals.for_car(ctx.car)) == map_size(Signals.fields())

    Repo.get_by!(TeslaMate.Accounts.UserCar, user_id: ctx.user.id, car_id: ctx.car.id)
    |> Repo.delete!()

    refute Signals.location_authorized?(@vin)
    refute Signals.accept?("Location", @vin)
    refute_received {:outgoing, _, _, _}
  end

  test "evidence filters include old logs without attributing them to a wake request", ctx do
    base = DateTime.utc_now() |> DateTime.truncate(:second)
    rows = for n <- 1..29, do: [DateTime.to_iso8601(DateTime.add(base, -n)), "probe_confirmed"]
    assert 29 == Activity.import_legacy(ctx.car.id, rows)
    assert 0 == Activity.import_legacy(ctx.car.id, rows)
    assert :ok = Activity.record(ctx.car.id, "connected", "telemetry", base)
    view = Activity.overview(ctx.car.id, DateTime.add(base, -40), "legacy", 7)
    assert view.counts == %{"legacy" => 29, "telemetry" => 1, "all" => 30}
    assert view.page == 2 and length(view.rows) == 5
    {:ok, live, _} = live(ctx.conn, "/sleep")
    assert has_element?(live, "#wake-evidence [data-event=connected]")
    live |> element("button[phx-value-source=legacy]") |> render_click()
    refute has_element?(live, "#wake-evidence [data-event=connected]")
    live |> element(".event-pages button[phx-value-page='2']") |> render_click()
    assert has_element?(live, "#evidence-legacy-2")
    refute_received {:outgoing, _, _, _}
  end

  test "timeline merges car-scoped events and filters on the server", ctx do
    now = DateTime.utc_now()
    Repo.insert!(%TeslaMate.Log.Update{car_id: ctx.car.id, start_date: now, version: "2026.26"})

    Repo.insert!(%TeslaMate.Log.Drive{
      car_id: ctx.car.id,
      start_date: DateTime.add(now, -600),
      duration_min: 2,
      distance: 2.8
    })

    assert %{items: [{"update", _}, {"drive", _}]} =
             Fleet.journey(ctx.user, ctx.car.id, "all", "1")

    assert %{items: [{"drive", _}]} = Fleet.journey(ctx.user, ctx.car.id, "drive", "1")
    assert %{items: []} = Fleet.journey(TeslaMate.AccountFixtures.member(), ctx.car.id, "all", 1)
    {:ok, view, _} = live(ctx.conn, "/journey?type=update")
    assert has_element?(view, ".diary-day", "2026.26")
    refute has_element?(view, "article[data-type=drive]")
  end

  test "catalog, grants, and request bounds" do
    ops = Catalog.all()
    assert length(Catalog.commands()) == 72
    assert length(Enum.uniq_by(ops, & &1.id)) == length(ops)
    assert Enum.all?(ops, fn op -> Catalog.group(op.group) && op.scopes != [] end)
    assert map_size(Signals.fields()) == 261
    assert {:error, :invalid_scope} = Scopes.requested(["bogus"])
    assert {:ok, scopes} = Scopes.requested(["energy_cmds"])
    assert "energy_device_data" in scopes
    refute "vehicle_cmds" in scopes

    refute Scopes.location?(["vehicle_location"], %{
             "granular_access" => %{"hide_private" => true}
           })

    assert {:ok, %{"percent" => 82}} =
             Arguments.cast(Catalog.fetch("set_charge_limit"), %{"percent" => "82"})

    for v <- ["82x", "49", "101", "92.2", ["81"], %{}] do
      assert {:error, _} = Arguments.cast(Catalog.fetch("set_charge_limit"), %{"percent" => v})
    end

    assert {:error, :invalid_temperature} =
             Arguments.cast(Catalog.fetch("set_temps"), %{
               "driver_temp" => "21.1",
               "passenger_temp" => "22"
             })

    assert {:error, :invalid_date_range} =
             Arguments.cast(Catalog.fetch("charging_history"), %{
               "pageNo" => "1",
               "pageSize" => "2",
               "start_date" => "2026-06-01",
               "end_date" => "2026-05-31"
             })
  end

  test "a revoked session cannot issue a new intent or receive the delayed result", ctx do
    request = ticket(ctx, "vehicle")

    Application.put_env(:teslamate, :tesla_fleet_http, fn :get, @api <> @vin, _, _ ->
      Accounts.delete_session(ctx.token)
      {:ok, %{"response" => %{"vin" => @vin, "state" => "online"}}}
    end)

    assert {:error, :invalid_state} = submit(ctx, "vehicle", request)
    assert {:error, _} = Operations.issue(ctx.user, ctx.token, ctx.car.id, "vehicle")
  end

  test "a session revoked by the status check prevents pairing and the signed command", ctx do
    owner = self()

    Application.put_env(:teslamate, :tesla_fleet_http, fn
      :get, @api <> @vin, _, _ ->
        Accounts.delete_session(ctx.token)
        {:ok, %{"response" => %{"vin" => @vin, "state" => "online"}}}

      _, path, _, _ ->
        send(owner, {:unexpected, path})
        {:error, :unexpected_call}
    end)

    assert {:error, :invalid_state} = submit(ctx, "door_lock", ticket(ctx, "door_lock"))
    refute_received {:unexpected, _}
  end

  test "invoice delivery checks the original grant again after download", ctx do
    data = %{"data" => [%{"vin" => @vin, "invoices" => [%{"contentId" => "test-file"}]}]}
    [%{proof: ticket}] = Invoice.links(data, ctx.user, ctx.token, ctx.car)

    Application.put_env(:teslamate, :tesla_fleet_http, fn :get, _, _, _ ->
      Accounts.delete_session(ctx.token)
      {:ok, "%PDF-sample"}
    end)

    assert {:error, :invalid_invoice} = Invoice.fetch(ctx.user, ctx.token, ticket)
    assert [] = Invoice.links(data, ctx.user, ctx.token, ctx.car)
  end

  test "the response does not disclose private locations or credential aliases", ctx do
    grant = TeslaFleet.connection(ctx.user)
    grant |> Ecto.Changeset.change(scopes: ["vehicle_device_data"]) |> Repo.update!()

    Application.put_env(:teslamate, :tesla_fleet_http, fn :get, @api <> @vin, _, _ ->
      {:ok,
       %{
         "response" => %{
           "state" => "asleep",
           "battery_level" => 77,
           "nested" => [
             %{
               "lat" => 10,
               "longitude" => 20,
               "Location" => %{"value" => "sensitive"},
               "homeAddress" => "test",
               "PIN" => "1234",
               "privateKey" => "private",
               "refreshToken" => "token",
               "passcode" => "1234",
               "enabled" => true
             }
           ]
         }
       }}
    end)

    assert {:ok, %{"state" => "asleep", "battery_level" => 77, "nested" => [nested]}} =
             submit(ctx, "vehicle", ticket(ctx, "vehicle"))

    assert nested == %{"enabled" => true}
  end

  test "cell charts have exact high and low readings, synchronized identifiers and axes", ctx do
    start = DateTime.add(DateTime.utc_now(), -800)
    last = DateTime.add(start, 780)

    for {at, low, high} <- [{start, 3.501, 3.511}, {last, 3.510, 3.518}] do
      :ok = ingest("BrickVoltageMin", low, at)
      :ok = ingest("BrickVoltageMax", high, at)
      :ok = ingest("ModuleTempMin", 12.0, at)
      :ok = ingest("ModuleTempMax", 12.5, at)
    end

    :ok = ingest("NumBrickVoltageMin", 3, start)
    :ok = ingest("NumBrickVoltageMax", 4, DateTime.add(start, 1))
    :ok = ingest("NumModuleTempMin", 2, last)
    :ok = ingest("BrickVoltageMin", 3.0, DateTime.add(last, 1))
    {:ok, view, html} = live(ctx.conn, "/battery?car=#{ctx.car.id}")
    v = "#cell-trend-voltage-#{ctx.car.id}"
    t = "#cell-trend-temperature-#{ctx.car.id}"
    assert has_element?(view, "#{v}[phx-hook=LineChart] .cell-trend__scale", "10.0 mV")
    assert has_element?(view, "#{v} .cell-trend__scale", "8.0 mV")
    assert has_element?(view, "#{v} [role=slider][aria-valuemax='2']")
    assert has_element?(view, "#{v} .line-chart__gap")
    assert has_element?(view, "#{t} .cell-trend__scale", "最高 / 最低")
    assert has_element?(view, "#{t} .cell-trend__scale", "0.5 °C")

    points = fn selector ->
      html
      |> Floki.parse_document!()
      |> Floki.attribute(selector, "data-points")
      |> hd()
      |> Jason.decode!()
    end

    assert [a, b] = points.(v)
    assert a["details"] == "最低 3.501 V · #3\n最高 3.511 V"
    assert b["details"] == "最低 3.510 V\n最高 3.518 V"
    assert b["formatted"] == "压差 8.0 mV"
    assert b["x"] > a["x"] and b["y"] > a["y"]
    assert [c, d] = points.(t)
    assert c["y"] == 100 and d["y"] == 100
    assert d["details"] == "最低 12.0 °C · #2\n最高 12.5 °C"
    refute_received {:outgoing, _, _, _}
  end

  test "samples separated by a long sleep can be inspected individually on a phone", ctx do
    start = DateTime.add(DateTime.utc_now(), -2400)

    for seconds <- [0, 10, 2200, 2210] do
      at = DateTime.add(start, seconds)
      :ok = ingest("ModuleTempMin", 11.5, at)
      :ok = ingest("ModuleTempMax", 12.0, at)
    end

    {:ok, view, html} = live(ctx.conn, "/battery?car=#{ctx.car.id}")
    selector = "#cell-trend-temperature-#{ctx.car.id}"
    assert has_element?(view, "#{selector} header", "按采样顺序")
    assert has_element?(view, "#{selector} [data-chart-prev][aria-label='上一组温差']")
    assert has_element?(view, "#{selector} [data-chart-next][aria-disabled=true]")
    assert has_element?(view, "#{selector} [data-chart-index]", "4 / 4")

    points =
      html
      |> Floki.parse_document!()
      |> Floki.attribute(selector, "data-points")
      |> hd()
      |> Jason.decode!()

    assert Enum.map(points, & &1["x"]) == [12.0, 244.0, 476.0, 708.0]

    times =
      for seconds <- [0, 10, 2200, 2210] do
        TeslaMateWeb.PlatformComponents.sample_time(DateTime.add(start, seconds))
      end

    assert Enum.map(points, & &1["label"]) == times
    assert has_element?(view, "#{selector} .line-chart__gap")
    refute_received {:outgoing, _, _, _}
  end

  test "voltage history cannot displace infrequent temperature readings", ctx do
    at = DateTime.add(DateTime.utc_now(), -5000)

    for {field, value} <- [{"ModuleTempMin", -2.0}, {"ModuleTempMax", -1.5}] do
      :ok = ingest(field, value, at)
    end

    samples =
      for i <- 1..500, {kind, value} <- [{"BrickVoltageMin", 3.7}, {"BrickVoltageMax", 3.709}] do
        %{car_id: ctx.car.id, kind: kind, measured_at: DateTime.add(at, i), value: value}
      end

    {1000, _} = Repo.insert_all("battery_extrema", samples)
    report = Cells.report(ctx.car.id)
    assert [%{at: ^at, spread: 0.5}] = report.temperature.points
    assert length(report.voltage.points) == 60
    assert hd(report.voltage.points).at == DateTime.add(at, 441)
    assert report.voltage.latest.at == DateTime.add(at, 500)
  end

  describe "smart capture" do
    setup do
      Application.put_env(:teslamate, :smart_capture, true)
      :ok
    end

    test "records the first trip position immediately and the next one five seconds later", ctx do
      owner = self()
      settings = TeslaMate.Settings.get_car_settings!(ctx.car)

      {:ok, _} =
        TeslaMate.Settings.update_car_settings(settings, %{enabled: true, polling_interval: 0})

      car = Repo.preload(ctx.car, :settings, force: true)
      counter = :atomics.new(1, [])

      Application.put_env(:teslamate, :tesla_fleet_http, fn
        :get, @api <> @vin, _, nil ->
          {:ok, %{"response" => %{"vin" => @vin, "state" => "online"}}}

        :get, @api <> @vin <> "/vehicle_data?" <> _, _, nil ->
          n = :atomics.add_get(counter, 1, 1)
          ts = System.system_time(:millisecond)
          send(owner, {:detail, n, ts})

          {:ok,
           %{
             "response" => %{
               "id" => 300,
               "vehicle_id" => 301,
               "vin" => @vin,
               "state" => "online",
               "vehicle_config" => %{"car_type" => "model3", "timestamp" => ts},
               "vehicle_state" => %{
                 "timestamp" => ts,
                 "car_version" => "2026.32 0000",
                 "odometer" => 2000 + n / 10
               },
               "charge_state" => %{
                 "timestamp" => ts,
                 "charging_state" => "Disconnected",
                 "battery_level" => 51
               },
               "drive_state" => %{
                 "timestamp" => ts,
                 "latitude" => 32.01 + n / 10000,
                 "longitude" => 111.2,
                 "shift_state" => "D",
                 "speed" => 25,
                 "power" => 10
               },
               "climate_state" => %{"timestamp" => ts, "is_preconditioning" => false}
             }
           }}

        _, url, _, _ ->
          flunk("Unexpected vehicle call " <> url)
      end)

      pid = start_supervised!({TeslaMate.Vehicles.Vehicle, car: car, name: :moving_window_test})
      assert :ok = ingest("VehicleSpeed", 25)
      assert_receive {:detail, 1, start}, 1500
      assert eventually(fn -> match?({{:driving, :available, _}, _}, :sys.get_state(pid)) end)
      assert :ok = ingest("Gear", "ShiftStateD")
      assert :ok = ingest("VehicleSpeed", 26)
      assert_receive {:detail, 2, next}, 6800
      assert (next - start) in 4950..6800

      assert eventually(fn ->
               Repo.aggregate(TeslaMate.Log.Position, :count) >= 3
             end)

      assert %{state: :driving, speed: 40} = TeslaMate.Vehicles.Vehicle.summary(pid)
      assert :ok = ingest("Gear", "ShiftStateP")
      assert {{:driving, :available, _}, %{window: %{activity: :tail}}} = :sys.get_state(pid)
      assert :ok = ingest("BMSState", "BMSStateStandby")
      assert {:start, %{window: %{deadline: nil}}} = :sys.get_state(pid)
      refute_receive {:detail, _, _}, 100
      assert Repo.one!(TeslaMate.Log.State).end_date != nil
    end

    test "passive, canceled or already-upgraded subscriptions are not overwritten", ctx do
      alias TeslaMate.TeslaFleet.MotionSubscription
      :ok = MotionSubscription.request(ctx.car.id)
      grant = TeslaFleet.connection(ctx.user)
      request = Repo.get_by!(TeslaMate.Accounts.UserCar, car_id: ctx.car.id).motion_requested_at
      assert request != nil
      :ok = MotionSubscription.cancel(ctx.car.id)
      update_enabled(ctx.car)
      assert :check = MotionSubscription.sync(ctx.user, grant, ctx.car.id, @vin, request)
      refute_received {:outgoing, _, _, _}
      fields = Signals.motion_fields(%{"PackVoltage" => %{"interval_seconds" => 5}})
      config = %{"hostname" => "rx.example.com", "port" => 8444, "fields" => fields}

      local = %{
        "telemetry_host" => "rx.example.com",
        "telemetry_port" => 8444,
        "telemetry_ca" => "-----BEGIN CERTIFICATE-----\nmock"
      }

      assert {:ok, ^config} = MotionSubscription.merge(config, local)
    end

    test "failed status probes are gaps; rate limits apply per grant and do not imply sleep",
         ctx do
      car = update_enabled(ctx.car)
      owner = self()

      Application.put_env(:teslamate, :tesla_fleet_http, fn :get, _, _, _ ->
        send(owner, :limited)
        {:error, :rate_limited}
      end)

      delays = TeslaFleet.CloudStatus.sample()
      assert_received :limited
      assert TeslaFleet.CloudStatus.sample(delays) == delays
      refute_received :limited
      assert is_nil(TeslaFleet.Motion.status(car.id).cloud)
      now = DateTime.utc_now()
      TeslaFleet.CloudStatus.record(car.id, "asleep", DateTime.add(now, -900))
      TeslaFleet.CloudStatus.record(car.id, "online", DateTime.add(now, -60))
      periods = TeslaFleet.CloudStatus.periods(car.id, DateTime.add(now, -86400), now)
      profile = TeslaMate.SleepProfile.build([], [], 1, now, periods)
      assert profile.totals.asleep == 180
      assert profile.totals.online == 60
      assert profile.totals.unknown == 86160
      assert profile.wake_count == 0
    end

    test "MQTT reasserts filters when the broker restores a session" do
      assert {:ok, :state, actions} = TeslaFleet.MqttHandler.connection(:up, :state)
      assert {:subscribe, "fleet/+/connectivity", qos: 1} in actions
      assert {:subscribe, "fleet/+/v/+", qos: 1} in actions
      assert {:ok, :state} = TeslaFleet.MqttHandler.connection(:down, :state)
    end

    test "rereads the cloud list, never vehicle_data or wake_up, and closes on sleep", ctx do
      alias TeslaMate.TeslaFleet.CloudStatus
      owner = self()

      Application.put_env(:teslamate, :tesla_fleet_http, fn method, url, _, body ->
        send(owner, {:outgoing, method, url, body})
        {:ok, %{"response" => [%{"vin" => @vin, "state" => "asleep"}]}}
      end)

      assert %{} = CloudStatus.sample()
      refute_received {:outgoing, _, _, _}
      car = update_enabled(ctx.car)
      :ok = Phoenix.PubSub.subscribe(TeslaMate.PubSub, "fleet:window:#{car.id}")
      CloudStatus.sample()

      assert_received {:outgoing, :get,
                       "https://fleet-api.prd.cn.vn.cloud.tesla.cn/api/1/vehicles", nil}

      assert_received {:fleet_signal, :rest, at}

      assert [%{state: :asleep, start_date: ^at}] =
               CloudStatus.periods(car.id, DateTime.add(at, -60), DateTime.add(at, 20))

      assert TeslaFleet.Motion.status(car.id).cloud.state == "asleep"
      refute_received {:outgoing, _, _, _}

      {:ok, view, _} = live(ctx.conn, "/sleep")
      assert has_element?(view, ".sleep-lane")
      render_hook(view, "refresh", %{})

      view
      |> form("#sleep-dates", %{"from" => "2024-01-10", "to" => "2024-04-30"})
      |> render_submit()

      view |> element("#sleep-months button[phx-value-month='2024-03']") |> render_click()
      render_hook(view, "refresh", %{})
      assert has_element?(view, "#sleep-months [aria-pressed=true]", "2024-03")
      refute_received {:outgoing, _, _, _}
    end

    test "status query discards a response if the car was turned off during HTTP", ctx do
      car = update_enabled(ctx.car)

      Application.put_env(:teslamate, :tesla_fleet_http, fn :get, _, _, nil ->
        Repo.update!(Ecto.Changeset.change(car.settings, enabled: false))
        {:ok, %{"response" => [%{"vin" => @vin, "state" => "online"}]}}
      end)

      TeslaFleet.CloudStatus.sample()
      assert is_nil(TeslaFleet.Motion.status(car.id).cloud)
    end

    test "no restart on an occupied seat or a web page, only fresh motion", ctx do
      stub("asleep")
      car = update_enabled(ctx.car)
      start_supervised!({TeslaMate.Vehicles.Vehicle, car: car, name: :smart_start_test})
      assert :ok = ingest("DriverSeatOccupied", true)
      assert :ok = ingest("BMSState", "BMSStateSupport")
      assert :ok = ingest("VehicleSpeed", 0)
      assert :ok = ingest("Gear", "ShiftStateP")
      {:ok, _, _} = live(ctx.conn, "/driving")
      refute_receive {:outgoing, _, _, _}, 150
      assert :ok = ingest("Gear", "ShiftStateD")
      assert_receive {:outgoing, :get, @api <> @vin, nil}, 1500
      refute_receive {:outgoing, _, _, _}, 150
    end

    test "a rejected refresh is surfaced once until reauthorization", ctx do
      grant = TeslaFleet.connection(ctx.user)

      grant
      |> Ecto.Changeset.change(expires_at: DateTime.add(DateTime.utc_now(), -120))
      |> Repo.update!()

      owner = self()

      Application.put_env(:teslamate, :tesla_fleet_http, fn :post,
                                                            "https://auth.tesla.cn/oauth2/v3/token",
                                                            _,
                                                            _ ->
        send(owner, :refresh_rejected)
        {:error, :authorization_expired}
      end)

      assert {:error, :authorization_expired} = TeslaFleet.refresh_if_needed()
      assert_received :refresh_rejected
      assert TeslaFleet.reconnect_required?(ctx.user)
      assert :ok = TeslaFleet.refresh_if_needed()

      assert {:error, :authorization_expired} =
               TeslaFleet.with_grant(ctx.user, fn _ -> flunk() end)

      refute_received :refresh_rejected
      {:ok, view, _} = live(ctx.conn, "/sleep")
      assert has_element?(view, "a[href='/tesla-account#permissions']", "重新授权")
      page = get(ctx.conn, "/tesla-account") |> html_response(200)
      assert page =~ "需要重新授权"
      assert page =~ "上次授予"
      refute page =~ "已授权"
      refute page =~ "/tesla-account/check"
      refute page =~ "/tesla-account/configure"

      assert [_] =
               page
               |> Floki.parse_document!()
               |> Floki.find("input[value=vehicle_location][checked]")

      Application.put_env(:teslamate, :tesla_fleet_http, fn
        :post, _, _, _ ->
          {:ok,
           %{
             "access_token" => "new-token",
             "refresh_token" => "new-refresh",
             "expires_in" => 3600,
             "scope" => @scope
           }}

        :get, _, _, nil ->
          {:ok, %{"response" => [%{"vin" => @vin, "id" => 300, "vehicle_id" => 301}]}}
      end)

      assert {:ok, _} = TeslaFleet.connect("new-code", ctx.user, ctx.token)
      refute TeslaFleet.reconnect_required?(ctx.user)
      updated = get(ctx.conn, "/tesla-account") |> html_response(200)
      assert updated =~ "已授权"
      assert updated =~ "/tesla-account/check"
      refute updated =~ "上次授予"
      refute updated =~ "需要重新授权"
      refute TeslaMate.Settings.get_car_settings!(ctx.car).enabled
    end

    test "a network error during renewal can be retried", ctx do
      grant = TeslaFleet.connection(ctx.user)

      grant
      |> Ecto.Changeset.change(expires_at: DateTime.add(DateTime.utc_now(), -120))
      |> Repo.update!()

      Application.put_env(:teslamate, :tesla_fleet_http, fn _, _, _, _ ->
        {:error, :network_error}
      end)

      assert {:error, :network_error} = TeslaFleet.refresh_if_needed()
      refute TeslaFleet.reconnect_required?(ctx.user)
    end

    test "speed and gear use a live push on both pages with no full position; zero and stale handling",
         ctx do
      {:ok, view, _} = live(ctx.conn, "/driving?refresh=60")
      {:ok, home, _} = live(ctx.conn, "/dashboard")
      assert has_element?(view, "#drive-speed", "—")
      at = DateTime.add(DateTime.utc_now(), -3)
      assert :ok = ingest("VehicleSpeed", "25.0", at)
      assert :ok = ingest("Gear", "ShiftStateD", at)
      assert :ok = ingest("VehicleSpeed", 5, DateTime.add(at, -1))
      assert :ok = ingest("VehicleSpeed", 25, at)
      assert eventually(fn -> has_element?(view, "#drive-speed", "40") end)
      assert eventually(fn -> has_element?(home, "#home-speed", "40") end)
      assert has_element?(view, ".is-gear", "D")
      assert has_element?(view, "#speed-sample-time", "车辆上报")
      assert :ok = ingest("VehicleSpeed", 0, DateTime.add(at, 1))
      assert eventually(fn -> has_element?(view, "#drive-speed", ~r/^\s*0\s*$/) end)
      assert :ok = ingest("VehicleSpeed", 27, DateTime.add(at, 2))
      assert :ok = ingest("Gear", "ShiftStateP", DateTime.add(at, 2))
      assert eventually(fn -> has_element?(view, "#drive-speed", "—") end)
      assert 4 == length(TeslaFleet.Motion.history(ctx.car.id, DateTime.utc_now()))
      assert 0 == Repo.aggregate(TeslaMate.Log.Position, :count)
      refute_received {:outgoing, _, _, _}
    end

    test "no live value after a newer stop, expired sample, or lost access", ctx do
      assert :ok = ingest("VehicleSpeed", 30, DateTime.add(DateTime.utc_now(), -16))
      {:ok, view, _} = live(ctx.conn, "/driving?refresh=60")
      assert has_element?(view, "#drive-speed", "—")
      assert has_element?(view, "#driving-speed-history")
      assert :ok = ingest("VehicleSpeed", 30)
      assert eventually(fn -> has_element?(view, "#drive-speed", "48") end)
      assert :ok = ingest("BMSState", "BMSStateStandby")
      assert eventually(fn -> has_element?(view, "#drive-speed", "—") end)
      Repo.delete!(Repo.get_by!(TeslaMate.Accounts.UserCar, car_id: ctx.car.id))
      send(view.pid, {:motion_changed, ctx.car.id})
      assert eventually(fn -> not has_element?(view, "#drive-speed") end)
      refute_received {:outgoing, _, _, _}
    end

    test "standby and telemetry are visible without counting gaps as sleep", ctx do
      at = DateTime.add(DateTime.utc_now(), -450)
      assert :ok = ingest("BrickVoltageMin", 3.82, at)
      assert :ok = ingest("BMSState", "BMSStateDrive", DateTime.add(at, 30))
      assert :ok = ingest("BMSState", "BMSStateStandby", DateTime.add(at, 220))
      report = Fleet.sleep(ctx.user, ctx.car.id)
      assert report.profile.totals.unknown == 86400
      assert report.profile.wake_count == 0
      assert length(Enum.flat_map(report.observations, &elem(&1, 1))) in [2, 3]
      {:ok, view, _} = live(ctx.conn, "/sleep")
      assert has_element?(view, ".observation-lane .state-telemetry")
      assert has_element?(view, ".sleep-inspector", "缺少明确的休眠状态")
      view |> element("button[phx-value-start='obs-#{DateTime.to_unix(at)}']") |> render_click()
      assert has_element?(view, ".sleep-inspector", "采样时刻")
      refute_received {:outgoing, _, _, _}
    end

    test "one signed subscription upgrade keeps battery and companion fields", ctx do
      alias TeslaMate.TeslaFleet.{CloudStatus, MotionSubscription}

      local = %{
        "telemetry_host" => "rx.example.com",
        "telemetry_port" => 8444,
        "telemetry_ca" => "-----BEGIN CERTIFICATE-----\ntest\n-----END CERTIFICATE-----"
      }

      config = %{
        "hostname" => "rx.example.com",
        "port" => 8444,
        "fields" => %{
          "BMSState" => %{"interval_seconds" => 10, "include_fields" => ["Soc"]},
          "PackCurrent" => %{"interval_seconds" => 5}
        }
      }

      assert {:error, :receiver_mismatch} =
               MotionSubscription.merge(Map.put(config, "hostname", "other.example.com"), local)

      assert {:error, :receiver_mismatch} =
               MotionSubscription.merge(Map.put(config, "ca", "bad"), local)

      original = Application.get_env(:teslamate, :tesla_fleet_config)
      Application.put_env(:teslamate, :tesla_fleet_config, Map.merge(original, local))
      owner = self()

      Application.put_env(:teslamate, :tesla_fleet_http, fn
        :get, "https://fleet-api.prd.cn.vn.cloud.tesla.cn/api/1/vehicles", _, nil ->
          {:ok, %{"response" => [%{"state" => "asleep", "vin" => @vin}]}}

        :get, @api <> @vin <> "/fleet_telemetry_config", _, nil ->
          send(owner, :check_fields)
          {:ok, %{"response" => %{"config" => config, "key_paired" => true}}}

        :post, @proxy <> "fleet_telemetry_config", _, body ->
          send(owner, {:configured, Jason.decode!(body)})
          {:ok, %{"response" => %{"updated_vehicles" => 1}}}

        _, url, _, _ ->
          flunk("unexpected " <> url)
      end)

      car = update_enabled(ctx.car)
      CloudStatus.sample()
      refute_received :check_fields
      MotionSubscription.request(car.id)
      CloudStatus.sample()
      assert_received :check_fields
      assert_received {:configured, %{"config" => %{"fields" => fields}, "vins" => [@vin]}}
      assert fields["PackCurrent"] == config["fields"]["PackCurrent"]
      assert fields["BMSState"]["include_fields"] == ["Soc"]
      assert fields["VehicleSpeed"]["interval_seconds"] == 1
      assert fields["Gear"]["interval_seconds"] == 1
      refute Map.has_key?(fields, "Location")
      CloudStatus.sample()
      refute_received :check_fields
      refute_received {:configured, _}
    end
  end

  defp eventually(fun, tries \\ 45)
  defp eventually(fun, 0), do: fun.()

  defp eventually(fun, tries) do
    if fun.() do
      true
    else
      Process.sleep(20)
      eventually(fun, tries - 1)
    end
  end
end
