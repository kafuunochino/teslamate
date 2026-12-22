defmodule TeslaMateWeb.SleepLiveTest do
  use TeslaMateWeb.ConnCase, async: false
  import Mock
  alias TeslaMate.{Fleet, Log, Repo}
  alias TeslaMate.Log.{State, Drive, Position}
  alias TeslaMate.TeslaFleet.Activity

  setup do
    cars =
      for name <- ["小溪", "海岸"] do
        id = System.unique_integer([:positive])
        {:ok, car} = Log.create_car(%{eid: id, vid: id, vin: "LOG#{id}", name: name, model: "Y"})
        car
      end

    [first, other] = cars
    now = DateTime.utc_now()
    date = DateTime.add(now, -300)

    Repo.insert!(%State{
      car_id: first.id,
      state: :asleep,
      start_date: DateTime.add(now, -4000),
      end_date: date
    })

    Repo.insert!(%State{
      car_id: first.id,
      state: :online,
      start_date: date,
      end_date: DateTime.add(now, -120)
    })

    Repo.insert!(%Drive{car_id: first.id, start_date: date, end_date: DateTime.add(now, -200)})

    Repo.insert!(%Position{
      car_id: first.id,
      date: date,
      battery_level: 83,
      latitude: Decimal.new(32),
      longitude: Decimal.new(118)
    })

    %{first: first, other: other}
  end

  test "groups recorded wake-ups and lets the reader inspect periods without navigating", %{
    conn: conn,
    first: car,
    other: other
  } do
    {:ok, view, _} = live(conn, "/sleep?car=#{car.id}")
    assert has_element?(view, "#sleep-metrics", "1 次")
    assert has_element?(view, "#state-events", "有行程")
    view |> element("button[phx-value-kind=all]") |> render_click()
    assert has_element?(view, "#state-events", "未记录")
    render_click(view, :select_range, %{"days" => "7"})
    assert_patch(view, "/sleep?car=#{car.id}&days=7")
    assert has_element?(view, ".range-picker .is-active", "7 天")
    view |> element("#vehicle-picker") |> render_change(%{"vehicle" => %{"id" => other.id}})
    assert_patch(view, "/sleep?car=#{other.id}&days=7")
    assert has_element?(view, ".sleep-inspector", "没有状态记录")
    refute has_element?(view, "#state-events", "有行程")
  end

  @sept %{"from" => "2024-09-01", "to" => "2024-09-30"}
  @first ~U[2024-08-31 16:00:00.000000Z]
  @until ~U[2024-09-30 16:00:00.000000Z]

  defp previous_month(car) do
    for {state, start, finish} <- [
          {:asleep, DateTime.add(@first, -3_600), @first},
          {:online, @first, DateTime.add(@first, 120)},
          {:asleep, DateTime.add(@first, 120), DateTime.add(@until, -60)},
          {:online, DateTime.add(@until, -60), DateTime.add(@until, 600)}
        ] do
      Repo.insert!(%State{car_id: car.id, state: state, start_date: start, end_date: finish})
    end
  end

  test "custom dates cover both calendar edges in Beijing across every source", %{
    conn: conn,
    current_user: user,
    first: car,
    other: other
  } do
    previous_month(car)

    :ok =
      Activity.record(car.id, "disconnected", "telemetry", DateTime.add(@first, -1, :microsecond))

    :ok = Activity.record(car.id, "connected", "telemetry", @first)
    :ok = Activity.record(car.id, "standby", "telemetry", DateTime.add(@until, -1, :microsecond))
    :ok = Activity.record(car.id, "drive", "telemetry", @until)
    :ok = Activity.record(other.id, "sentry", "telemetry", @first)

    for at <- [@first, @until] do
      Repo.insert_all(
        "fleet_actions",
        [
          %{
            car_id: car.id,
            user_id: user.id,
            nonce_hash: :crypto.strong_rand_bytes(32),
            state: "ok",
            operation: "wake_up",
            inserted_at: at,
            updated_at: at
          }
        ],
        prefix: "private"
      )
    end

    report = Fleet.sleep(user, car.id, @sept)
    assert report.profile.wake_count == 2
    assert report.profile.short_count == 1

    assert report.profile.totals == %{
             unknown: 0,
             asleep: 30 * 86_400 - 180,
             online: 180,
             offline: 0
           }

    assert report.earliest == ~D[2024-08-31]
    assert is_nil(report.live)
    assert report.range.historical?
    assert Enum.sort(Map.keys(report.observations)) == [~D[2024-09-01], ~D[2024-09-30]]

    {:ok, view, _} = live(conn, "/sleep?car=#{car.id}")
    assert is_reference(:sys.get_state(view.pid).socket.assigns.refresh_timer)
    view |> form("#sleep-dates", @sept) |> render_submit()
    assert_patch(view, "/sleep?car=#{car.id}&from=2024-09-01&to=2024-09-30")
    assert is_nil(:sys.get_state(view.pid).socket.assigns.refresh_timer)
    assert has_element?(view, "#sleep-range", "共 30 天")
    assert has_element?(view, "#sleep-range", "2024-08-31")
    assert has_element?(view, "#sleep-month option[selected]", "2024 年 9 月")
    assert has_element?(view, "#sleep-metrics", "2 次")
    assert has_element?(view, "#state-events", "计至区间末")
    assert has_element?(view, "#evidence-all-1", "车辆接入遥测")
    assert has_element?(view, "#evidence-all-1", "电池待机")
    refute has_element?(view, "#evidence-all-1", "哨兵模式布防")
    refute has_element?(view, "#evidence-all-1 [data-event=drive]")
    refute has_element?(view, "#evidence-all-1 [data-event=disconnected]")
    assert has_element?(view, "button[phx-value-source=wake] strong", "1")
    assert has_element?(view, "button[phx-value-source=all] strong", "3")
    refute has_element?(view, ".sleep-policy")
    refute has_element?(view, ".report-toolbar .is-active")

    view |> element("button[phx-value-kind=short]") |> render_click()
    refute has_element?(view, "#state-events", "计至区间末")
    assert has_element?(view, "#state-events", "2024-09-01 00:00:00")
    view |> element("button[phx-value-source=wake]") |> render_click()
    assert has_element?(view, "#evidence-wake-1", "请求唤醒")
    render_click(view, :refresh)
    assert has_element?(view, "#evidence-wake-1", "请求唤醒")
    assert is_nil(:sys.get_state(view.pid).socket.assigns.refresh_timer)
    view |> element("#vehicle-picker") |> render_change(%{"vehicle" => %{"id" => other.id}})
    assert_patch(view, "/sleep?car=#{other.id}&from=2024-09-01&to=2024-09-30")
    assert has_element?(view, "#evidence-all-1", "哨兵模式布防")
    refute has_element?(view, "#evidence-all-1", "请求唤醒")
    render_click(view, :select_range, %{"days" => "180"})
    assert_patch(view, "/sleep?car=#{other.id}&days=180")
    assert is_reference(:sys.get_state(view.pid).socket.assigns.refresh_timer)
  end

  test "dense cloud observations merge up to the grace interval and preserve outages and date edges",
       %{first: car, current_user: user} do
    for {offset, value} <- [
          {-180, "asleep"},
          {0, "online"},
          {180, "online"},
          {390, "online"},
          {601, "online"},
          {781, "offline"},
          {900, "asleep"}
        ] do
      TeslaMate.TeslaFleet.CloudStatus.record(car.id, value, DateTime.add(@first, offset))
    end

    edge = DateTime.add(@first, 900)
    rows = TeslaMate.TeslaFleet.CloudStatus.periods(car.id, @first, edge)

    assert Enum.map(
             rows,
             &{&1.state, DateTime.diff(&1.start_date, @first), DateTime.diff(&1.end_date, @first)}
           ) ==
             [{:asleep, -180, 0}, {:online, 0, 570}, {:online, 601, 781}, {:offline, 781, 900}]

    report = Fleet.sleep(user, car.id, @sept)
    assert report.earliest == ~D[2024-08-31]
    assert report.profile.wake_count == 1
    assert report.profile.totals.online == 750
    assert report.profile.totals.asleep == 180
    assert report.profile.totals.offline == 119
  end

  test "month picker, monthly timeline and pagination keep their own scopes", %{
    conn: conn,
    first: car
  } do
    previous_month(car)

    for offset <- 0..25,
        do: Activity.record(car.id, "standby", "telemetry", DateTime.add(@first, offset))

    Activity.record(car.id, "locked", "telemetry", @until)
    Activity.record(car.id, "drive", "telemetry", DateTime.add(@until, 32, :day))

    {:ok, view, _} = live(conn, "/sleep?car=#{car.id}")
    view |> form("#sleep-month-filter", %{"month" => "2024-09"}) |> render_change()
    assert_patch(view, "/sleep?car=#{car.id}&from=2024-09-01&to=2024-09-30")
    assert has_element?(view, "#sleep-from[value='2024-09-01']")
    refute has_element?(view, "#sleep-months")
    refute has_element?(view, "#evidence-all-1", "车辆上锁")
    assert has_element?(view, "button[phx-value-source=all] strong", "26")

    view
    |> form("#sleep-dates", %{"from" => "2024-08-20", "to" => "2024-10-03"})
    |> render_submit()

    assert_patch(view, "/sleep?car=#{car.id}&from=2024-08-20&to=2024-10-03")
    assert has_element?(view, "#sleep-months [aria-pressed=true]", "2024-10")
    assert has_element?(view, ".sleep-day time[datetime='2024-10-03']")
    refute has_element?(view, ".sleep-day time[datetime='2024-09-01']")
    assert has_element?(view, ".last-observation", "2024-10-01")
    assert has_element?(view, "#evidence-all-1", "车辆上锁")
    refute has_element?(view, "#evidence-all-1", "电池进入驱动状态")
    assert has_element?(view, "button[phx-value-source=all] strong", "27")
    view |> element("button[phx-value-source=telemetry]") |> render_click()
    view |> element("button[phx-value-page='2']") |> render_click()
    assert has_element?(view, "#evidence-telemetry-2", "电池待机")
    view |> element("#sleep-months button[phx-value-month='2024-09']") |> render_click()
    assert has_element?(view, "#sleep-months [aria-pressed=true]", "2024-09")
    assert has_element?(view, ".sleep-day time[datetime='2024-09-01']")
    assert has_element?(view, ".last-observation", "2024-09-01")
    assert has_element?(view, "#evidence-telemetry-2", "电池待机")
    assert has_element?(view, "button[phx-value-source=all] strong", "27")
    assert has_element?(view, "#sleep-metrics", "2 次")
    render_click(view, :refresh)
    assert has_element?(view, "#sleep-months [aria-pressed=true]", "2024-09")

    assert has_element?(
             view,
             ".sleep-day a[href='/sleep?car=#{car.id}&from=2024-09-02&to=2024-09-02#sleep-metrics']"
           )

    assert is_nil(:sys.get_state(view.pid).socket.assigns.refresh_timer)
  end

  test "an invalid form keeps the report and an invalid link explicitly discloses the fallback",
       %{conn: conn, first: car} do
    {:ok, view, _} = live(conn, "/sleep?car=#{car.id}&from=2025-02-30&to=2025-03-02")
    assert has_element?(view, "#sleep-date-error", "最近 24 小时")
    assert has_element?(view, "#sleep-metrics", "1 次")

    reversed = %{"from" => "2025-03-02", "to" => "2025-03-01"}
    view |> form("#sleep-dates", reversed) |> render_change()
    render_click(view, :refresh)
    assert has_element?(view, "#sleep-from[value='2025-03-02']")
    view |> form("#sleep-dates", reversed) |> render_submit()
    assert has_element?(view, "#sleep-date-error", "开始日期不能晚于结束日期")
    assert has_element?(view, "#sleep-metrics", "1 次")
    assert has_element?(view, ".report-toolbar .is-active", "24 小时")
    refute_patched(view)
  end

  test "displays local confirmation outcomes only for the selected car", %{
    conn: conn,
    first: first,
    other: other
  } do
    current = first.id

    reading = %TeslaMate.Vehicles.Vehicle.Summary{
      state: :asleep,
      healthy: true,
      checking_activity: false,
      wake_log: [%{checks: 4, at: System.system_time(:second), outcome: :asleep}]
    }

    with_mock TeslaMate.Vehicles, [:passthrough],
      summary: fn
        ^current -> reading
        _ -> nil
      end do
      {:ok, view, _} = live(conn, "/sleep?car=#{first.id}")
      assert has_element?(view, "#wake-checks", "轻量在线 4 次")
      assert has_element?(view, "#wake-checks", "回到休眠 · 未读详情")
      view |> element("#vehicle-picker") |> render_change(%{"vehicle" => %{"id" => other.id}})
      assert_patch(view, "/sleep?car=#{other.id}&days=1")
      refute has_element?(view, "#wake-checks")
    end
  end

  test "links comparable parking endpoints to the correct trips", %{conn: conn, first: car} do
    [second] = Repo.all(Drive)
    arrival_time = DateTime.add(second.start_date, -6_000)

    point = fn time, level ->
      Repo.insert!(%Position{
        car_id: car.id,
        date: time,
        odometer: 2500.0,
        battery_level: level,
        latitude: Decimal.new(32),
        longitude: Decimal.new(118)
      })
    end

    arrival = point.(arrival_time, 82)
    departure = point.(second.start_date, 80)

    first =
      Repo.insert!(%Drive{
        car_id: car.id,
        start_date: DateTime.add(arrival_time, -1000),
        end_date: arrival_time,
        end_position_id: arrival.id
      })

    Repo.update!(Ecto.Changeset.change(second, start_position_id: departure.id))
    {:ok, view, _} = live(conn, "/sleep?car=#{car.id}")
    assert has_element?(view, "#parking-history", "下降 2 个百分点")
    assert has_element?(view, "#parking-history a[href='/trips/#{first.id}']")
    assert has_element?(view, "#parking-history a[href='/trips/#{second.id}']")
    # The wake at the exact start of the outgoing trip is outside the parking interval.
    assert has_element?(view, "#parking-history", "休眠后上线 0 次")
  end

  @tag platform_role: :member
  test "read-only diagnostics and vehicle overview respect grants", %{
    conn: conn,
    current_user: user,
    first: car
  } do
    {:ok, view, html} = live(conn, "/sleep?car=#{car.id}")
    refute html =~ car.name
    assert has_element?(view, ".empty-state", "尚未绑定车辆")
    assert Fleet.vehicles(user) == %{cars: [], reports: %{}}
    assert Fleet.sleep(user, car.id).car == nil
    assert Fleet.sleep(user, car.id, @sept).car == nil
    refute has_element?(view, "#sleep-range")
  end

  test "vehicle overview returns a single latest snapshot including empty cars", %{
    conn: conn,
    current_user: user,
    first: car,
    other: other
  } do
    overview = Fleet.vehicles(user)
    assert overview.reports[car.id].position.battery_level == 83
    assert overview.reports[car.id].state.state == :online
    assert overview.reports[other.id].position == nil
    {:ok, view, _} = live(conn, "/vehicles")
    assert has_element?(view, ".vehicle-access-card", "83%")
    assert has_element?(view, ".vehicle-access-card", "海岸")
    render_change(view, "search", %{"q" => "海岸"})
    assert has_element?(view, ".vehicle-access-card", "海岸")
    refute has_element?(view, ".vehicle-access-card", "83%")
    render_change(view, "search", %{"q" => ""})
    assert has_element?(view, ".vehicle-access-card", "83%")
  end

  test "out-of-range URL identifiers cannot fail a read or match another record", %{
    current_user: user
  } do
    for value <- ["999999999999", String.duplicate("8", 180), "3bad", %{}] do
      assert is_nil(TeslaMate.Accounts.get_accessible_car(user, value))
      assert is_nil(TeslaMate.Locations.get_geofence(user, value))
      assert is_nil(Fleet.trip(user, value))
      assert is_nil(Fleet.charge(user, value))
    end

    assert is_nil(TeslaMate.Accounts.get_accessible_car(user, "32768"))
    assert is_nil(TeslaMate.Accounts.get_user("9223372036854775808"))
  end

  test "home patches the car, refreshes saved samples in place and skips hidden ticks", %{
    conn: conn,
    first: car,
    other: other
  } do
    {:ok, view, _html} = live(conn, "/dashboard?car=#{car.id}")
    assert has_element?(view, ".vehicle-hero", "83%")
    token = :sys.get_state(view.pid).socket.assigns.refresh_token
    render_hook(view, "visibility", %{"visible" => false})

    Repo.insert!(%Position{
      car_id: car.id,
      date: DateTime.utc_now(),
      battery_level: 78,
      latitude: Decimal.new(32),
      longitude: Decimal.new(118)
    })

    send(view.pid, {:refresh, token})
    assert has_element?(view, ".vehicle-hero", "83%")
    render_hook(view, "visibility", %{"visible" => true})
    assert has_element?(view, ".vehicle-hero", "78%")
    view |> element("#vehicle-picker") |> render_change(%{"vehicle" => %{"id" => other.id}})
    assert_patch(view, "/dashboard?car=#{other.id}")
    assert has_element?(view, ".vehicle-hero", other.name)
    send(view.pid, %TeslaMate.Vehicles.Vehicle.Summary{car: car, battery_level: 77})
    refute has_element?(view, ".vehicle-hero", "77%")
    refute has_element?(view, ".vehicle-hero", "78%")
  end
end
