defmodule TeslaMateWeb.HistoryTest do
  use TeslaMateWeb.ConnCase, async: false
  alias TeslaMate.{AccountFixtures, Fleet, Log, Repo}
  alias TeslaMate.Log.{ChargingProcess, Charge, Position, Drive}

  setup do
    car = car_fixture()
    %{car: car, position: position_fixture(car)}
  end

  test "a Beijing-time filter applies to the whole report, chart, detail and return route", %{
    conn: conn,
    car: car,
    current_user: user
  } do
    day = Date.utc_today() |> Date.beginning_of_week() |> Date.add(-3)
    friday = DateTime.new!(day, ~T[13:15:00.000000])
    saturday = DateTime.new!(day, ~T[16:15:00.000000])
    trip(car, friday, 4.98)
    weekend = trip(car, saturday, 100.0)

    for {key, value} <- [{"short", 4.98}, {"long", 100.0}, {"night", 100.0}, {"weekend", 100.0}] do
      report = Fleet.trips(user, car.id, 90, 1, key)
      assert report.stats.count == 1
      assert report.stats.distance == value
      assert [%{value: ^value}] = report.daily_distance
    end

    assert Fleet.trips(user, car.id, 90, 1, "bogus").stats.count == 2

    {:ok, view, _} = live(conn, "/trips?car=#{car.id}&days=90")
    view |> form("#history-filter", kind: "night") |> render_change()
    assert_patch(view, "/trips?car=#{car.id}&days=90&kind=night")

    {:ok, detail, _} =
      view
      |> element("#trip-row-#{weekend.id} .table-action")
      |> render_click()
      |> follow_redirect(conn)

    assert has_element?(
             detail,
             ".back-link[href='/trips?car=#{car.id}&days=90&page=1&kind=night#trip-list']"
           )

    assert has_element?(detail, "#trip-series", "没有可绘制的采样")
  end

  test "route charts display valid zero signals and exclude samples belonging to another car", %{
    conn: conn,
    car: car,
    current_user: user,
    position: position
  } do
    drive = trip(car, DateTime.add(position.date, -15), 1.0)

    position
    |> Ecto.Changeset.change(drive_id: drive.id, speed: 0, power: -15, elevation: 0)
    |> Repo.update!()

    position_fixture(car_fixture())
    |> Ecto.Changeset.change(drive_id: drive.id, power: 78)
    |> Repo.update!()

    assert [%{speed: 0, power: -15}] = Fleet.trip(user, drive.id).positions
    {:ok, view, _} = live(conn, "/trips/#{drive.id}")
    assert has_element?(view, "#trip-series", "0 km/h")
    view |> element("button[phx-value-key=power]") |> render_click()
    assert has_element?(view, "#trip-series", "-15 kW")
    refute has_element?(view, "#trip-series", "78 kW")
    refute has_element?(view, "#trip-energy-summary", "+0 / -0 m")
    assert Fleet.trip(user, "99999999999999999999999999") == nil
  end

  test "all charges beyond 100 are reachable with stable ordering and full filtered totals", %{
    conn: conn,
    car: car,
    current_user: user,
    position: position
  } do
    [first | _] =
      for i <- 1..104, do: session(position, if(i <= 103, do: nil, else: Decimal.new(0)))

    report = Fleet.charging(user, car.id, 7, 6, "unpriced")
    assert report.pagination.total_count == 103
    assert report.pagination.total_pages == 6
    assert length(report.sessions) == 3
    assert List.last(report.sessions).id == first.id
    assert Decimal.equal?(report.stats.energy_added, 1030)
    assert report.stats.unpriced_count == 103
    assert report.stats.cost_count == 0
    assert Fleet.charging(user, car.id, 7, 1, "priced").stats.count == 1

    {:ok, view, _} = live(conn, "/charging?car=#{car.id}&days=7&kind=unpriced")
    view |> element("#charging-last") |> render_click()
    assert_patch(view, "/charging?car=#{car.id}&days=7&page=6&kind=unpriced")
    assert has_element?(view, "#charge-pagination", "第 101–103 条")
    view |> element("#charge-cost-edit-#{first.id}") |> render_click()
    view |> form("#charge-cost-form", charge_cost: %{cost: "12.01"}) |> render_change()
    render_click(view, "refresh_battery")
    assert has_element?(view, "#charge-cost-form input[value='12.01']")
    view |> form("#charge-cost-form", charge_cost: %{cost: "12.01"}) |> render_submit()
    assert has_element?(view, "#charge-pagination", "第 101–102 条")
    refute has_element?(view, "#charge-session-#{first.id}")
    render_click(view, "refresh_battery")
    assert has_element?(view, "#charge-pagination", "第 101–102 条")
  end

  test "explicit fast-charging samples, unknown types and paired price calculations", %{
    current_user: user,
    car: car,
    position: position,
    conn: conn
  } do
    fast = session(position, Decimal.new(20))
    sample(fast, 50, true)
    regular = session(position)
    sample(regular, 6, false)
    unknown = session(position, Decimal.new(8))
    unknown |> Ecto.Changeset.change(charge_energy_added: nil) |> Repo.update!()

    for {kind, id} <- [{"fast", fast.id}, {"regular", regular.id}, {"unknown", unknown.id}] do
      assert [%{id: ^id}] = Fleet.charging(user, car.id, 30, 1, kind).sessions
    end

    stats = Fleet.charging(user, car.id, 30).stats
    assert stats.paired_count == 1
    assert stats.cost_count == 2
    assert stats.unpriced_count == 1
    assert Decimal.equal?(stats.cost, 28)
    assert Decimal.equal?(stats.paired_cost, 20)
    {:ok, view, _} = live(conn, "/charging?car=#{car.id}")
    assert has_element?(view, ".metric-card", "¥2.00/kWh")
    view |> form("#history-filter", kind: "fast") |> render_change()
    assert_patch(view, "/charging?car=#{car.id}&days=90&kind=fast")
    assert has_element?(view, "#charge-pagination", "共 1 条")
  end

  @tag platform_role: :member
  test "details and exports recheck vehicle grants, including open sessions", %{
    conn: conn,
    current_user: user,
    car: car,
    position: position
  } do
    charge = session(position)
    sample(charge, 50, true)
    {:ok, grant} = AccountFixtures.grant(user, car)
    {:ok, view, _} = live(conn, "/charging/#{charge.id}?days=90&kind=fast&page=2")

    assert has_element?(
             view,
             ".back-link[href='/charging?car=#{car.id}&days=90&page=2&kind=fast#charge-list']"
           )

    assert has_element?(view, "#charge-summary", "50 kW")
    view |> element("button[phx-value-key=battery_level]") |> render_click()
    assert has_element?(view, "#charge-series", "67%")
    Repo.delete!(grant)
    render_click(view, "metric", %{"key" => "charger_power"})
    assert_redirect(view, "/charging")
    assert Fleet.charge(user, charge.id) == nil
    assert {:error, {:redirect, %{to: "/charging"}}} = live(conn, "/charging/#{charge.id}")

    for kind <- ["trips", "charging"] do
      assert conn |> get("/exports/#{kind}.csv?car=#{car.id}") |> response(404)
    end
  end

  test "exports the complete selected range in Beijing time with safe text and distinct zero costs",
       %{conn: conn, car: car, position: position} do
    for _ <- 1..24, do: session(position, Decimal.new(0))
    session(position)
    resp = get(conn, "/exports/charging.csv?car=#{car.id}&days=30&kind=priced")
    assert get_resp_header(resp, "cache-control") == ["private, no-store"]
    assert [download] = get_resp_header(resp, "content-disposition")
    assert download =~ ".csv"
    assert <<"\uFEFF", data::binary>> = response(resp, 200)
    rows = NimbleCSV.RFC4180.parse_string(data)
    assert length(rows) == 24
    assert Enum.all?(rows, &Decimal.equal?(Decimal.new(Enum.at(&1, 11)), 0))

    address =
      Repo.insert!(%TeslaMate.Locations.Address{
        osm_id: System.unique_integer([:positive]),
        osm_type: "node",
        latitude: Decimal.new("30"),
        longitude: Decimal.new("100"),
        raw: %{},
        display_name: "=2+2"
      })

    trip(car, position.date, 25.0)

    trip(car, position.date, 2.0)
    |> Ecto.Changeset.change(end_address_id: address.id)
    |> Repo.update!()

    csv = conn |> get("/exports/trips.csv?car=#{car.id}&days=30&kind=short") |> response(200)
    assert [row] = NimbleCSV.RFC4180.parse_string(csv)

    assert Enum.at(row, 1) ==
             Calendar.strftime(DateTime.add(position.date, 8, :hour), "%Y-%m-%d %H:%M:%S")

    assert Enum.at(row, 4) == "'=2+2"
    assert Enum.at(row, 7) == ""
  end

  defp car_fixture do
    id = System.unique_integer([:positive])
    {:ok, car} = Log.create_car(%{efficiency: 0.15, eid: id, vid: id, vin: "HISTORY#{id}"})
    car
  end

  defp position_fixture(car) do
    Repo.insert!(%Position{
      car_id: car.id,
      date: DateTime.add(DateTime.utc_now(), -3600),
      latitude: Decimal.new("33"),
      longitude: Decimal.new("115")
    })
  end

  defp trip(car, date, distance) do
    Repo.insert!(%Drive{
      car_id: car.id,
      start_date: date,
      end_date: DateTime.add(date, 120),
      distance: distance,
      duration_min: 2
    })
  end

  defp session(position, cost \\ nil) do
    Repo.insert!(%ChargingProcess{
      car_id: position.car_id,
      position_id: position.id,
      start_date: position.date,
      end_date: DateTime.add(position.date, 120),
      charge_energy_added: Decimal.new(10),
      duration_min: 2,
      cost: cost
    })
  end

  defp sample(session, power, fast) do
    Repo.insert!(%Charge{
      charging_process_id: session.id,
      date: session.start_date,
      charger_power: power,
      charge_energy_added: Decimal.new(0),
      battery_level: 67,
      fast_charger_present: fast,
      ideal_battery_range_km: Decimal.new("300")
    })
  end
end
