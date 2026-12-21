defmodule TeslaMateWeb.SleepLiveTest do
  use TeslaMateWeb.ConnCase, async: false
  import Mock
  alias TeslaMate.{Fleet, Log, Repo}
  alias TeslaMate.Log.{State, Drive, Position}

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
