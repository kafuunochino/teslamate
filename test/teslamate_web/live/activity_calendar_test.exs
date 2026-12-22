defmodule TeslaMateWeb.ActivityCalendarTest do
  use TeslaMateWeb.ConnCase, async: false

  alias TeslaMate.{ActivityCalendar, Log, Repo}
  alias TeslaMate.Log.{Drive, ChargingProcess, Update}

  setup do
    [car, other] =
      for name <- ["山岚", "其他车辆"] do
        id = System.unique_integer([:positive])
        {:ok, car} = Log.create_car(%{name: name, vin: "CAL#{id}", eid: id, vid: id})
        car
      end

    early = ~U[2023-12-31 15:59:00.000000Z]
    new_year = ~U[2023-12-31 16:00:00.000000Z]
    leap = ~U[2024-02-29 06:00:00.000000Z]

    drive =
      Repo.insert!(%Drive{
        car_id: car.id,
        start_date: early,
        end_date: new_year,
        distance: 2.4,
        duration_min: 1
      })

    Repo.insert!(%Drive{car_id: car.id, start_date: new_year, distance: 6.0})
    Repo.insert!(%Drive{car_id: other.id, start_date: new_year, distance: 145.0})

    for price <- [nil, Decimal.new("0"), Decimal.new("12.73")] do
      point =
        Repo.insert!(%TeslaMate.Log.Position{
          car_id: car.id,
          date: new_year,
          latitude: Decimal.new(30),
          longitude: Decimal.new(120)
        })

      Repo.insert!(%ChargingProcess{
        car_id: car.id,
        position_id: point.id,
        start_date: new_year,
        cost: price
      })
    end

    Repo.insert!(%Update{car_id: car.id, start_date: leap, end_date: leap, version: "2024.2.3"})
    Repo.insert!(%Update{car_id: other.id, start_date: leap, version: "private-software"})
    %{car: car, other: other, drive: drive}
  end

  test "time zone boundaries, free and unpriced charges, and updates are scoped by car", %{
    car: car,
    current_user: user
  } do
    report = ActivityCalendar.read(user, car.id, "2024-01-01")
    assert report.first == ~D[2023-12-31]
    assert report.latest == ~D[2024-02-29]
    assert report.year.days == 2
    assert report.year.km == 6.0
    assert report.year.drives == 1
    assert report.year.charges == 3
    assert report.year.priced == 2
    assert Decimal.equal?(report.year.cost, Decimal.new("12.73"))
    assert report.month.days == 1
    assert length(report.events) == 4
    assert [%Update{version: "2024.2.3"}] = report.updates

    for date <- [nil, "2023-02-29", %{"no" => "date"}] do
      assert ActivityCalendar.read(user, car.id, date).date == ~D[2024-02-29]
    end
  end

  test "browse selections survive refresh and link to historical details", %{
    conn: conn,
    car: car,
    drive: drive
  } do
    {:ok, view, _} = live(conn, "/calendar?car=#{car.id}")
    assert has_element?(view, "#calendar-activity", "2024.2.3")

    assert has_element?(
             view,
             "#calendar-activity a[href='/sleep?car=#{car.id}&from=2024-02-29&to=2024-02-29']",
             "查看当天休眠"
           )

    refute render(view) =~ "private-software"
    render_change(view, :date, %{"date" => "2023-12-31"})
    assert_patch(view, "/calendar?car=#{car.id}&date=2023-12-31")
    render_click(view, :refresh)
    assert has_element?(view, "#calendar-activity a[href='/trips/#{drive.id}']", "2.4 km")
    assert has_element?(view, "#calendar-date-2023-12-31[aria-current=date]")
    render_change(view, :year, %{"year" => "2024"})
    assert_patch(view, "/calendar?car=#{car.id}&date=2024-12-31")
    assert has_element?(view, "#calendar-activity", "当天没有")
    assert has_element?(view, "#year-updates", "2024.2.3")
  end

  @tag platform_role: :member
  test "unknown car IDs reveal no personal data", %{conn: conn, car: car} do
    {:ok, view, html} = live(conn, "/calendar?car=#{car.id}")
    refute html =~ "2024.2.3"
    refute html =~ car.name
    assert has_element?(view, ".empty-state", "尚未绑定车辆")
  end

  test "a car without records has a navigable calendar but no invented cost", %{
    current_user: user
  } do
    {:ok, car} = Log.create_car(%{eid: 12001, vid: 12210, vin: "CAL-EMPTY"})
    report = ActivityCalendar.read(user, car.id, nil)
    assert report.events == []
    assert report.date == report.today
    assert report.year.cost == nil
    assert report.year.days == 0
  end
end
