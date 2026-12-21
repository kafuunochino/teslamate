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
      for key <- [:tesla_fleet_config, :tesla_fleet_http, :activity_only, :passive_default],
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
    assert {:ok, %{"state" => "online"}} = submit(ctx, "wake_up", ticket(ctx, "wake_up"))
    assert_received {:outgoing, :post, @api <> @vin <> "/wake_up", "{}"}
    refute_received {:outgoing, _, _, _}

    assert [%{kind: "wake_up"}] =
             Activity.timeline(ctx.car.id, DateTime.add(DateTime.utc_now(), -30))

    assert {:error, :cooldown} = submit(ctx, "wake_up", ticket(ctx, "wake_up"))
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
end
