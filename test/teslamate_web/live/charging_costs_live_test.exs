defmodule TeslaMateWeb.ChargingCostsLiveTest do
  use TeslaMateWeb.ConnCase, async: false

  alias TeslaMate.{ChargeCosts, Fleet, Log, Repo}
  alias TeslaMate.Accounts.UserCar
  alias TeslaMate.Log.ChargingProcess

  setup do
    id = System.unique_integer([:positive])

    {:ok, car} =
      Log.create_car(%{eid: id, vid: id, vin: "COST#{id}", model: "3", efficiency: 0.153})

    charge = charge_fixture(car)
    %{car: car, charge: charge}
  end

  test "adds and edits actual cost, preserves telemetry and survives reopening", %{
    conn: conn,
    car: car,
    charge: charge
  } do
    {:ok, view, _} = live(conn, "/charging?car=#{car.id}")
    assert has_element?(view, "#charge-cost-value-#{charge.id}", "未填写")
    edit(view, charge)

    view |> form("#charge-cost-form", charge_cost: %{cost: "32.50"}) |> render_submit()

    assert has_element?(view, "#charge-cost-value-#{charge.id}", "¥32.50")
    assert has_element?(view, "#charge-cost-notice", "统计已更新")
    assert Repo.get!(ChargingProcess, charge.id).cost == Decimal.new("32.50")

    edit(view, charge)

    render_submit(view, "save_cost", %{
      "charge_cost" => %{"cost" => "31.28", "charge_energy_added" => "999", "car_id" => "0"}
    })

    stored = Repo.get!(ChargingProcess, charge.id)
    assert stored.cost == Decimal.new("31.28")
    assert stored.charge_energy_added == charge.charge_energy_added
    assert stored.start_date == charge.start_date
    assert stored.car_id == car.id

    {:ok, reopened, _} = live(conn, "/charging?car=#{car.id}")
    assert has_element?(reopened, "#charge-cost-value-#{charge.id}", "¥31.28")
  end

  test "distinguishes zero from unknown and excludes unknown charges from average cost", %{
    conn: conn,
    car: car,
    charge: charge,
    current_user: user
  } do
    charge_fixture(car, %{cost: Decimal.new("40.00"), charge_energy_added: Decimal.new("20")})
    report = Fleet.charging(user, car.id)
    assert report.stats.cost_count == 1
    assert Decimal.equal?(report.stats.priced_energy_added, Decimal.new("20"))

    {:ok, view, html} = live(conn, "/charging?car=#{car.id}")
    assert html =~ "¥2.00/kWh"
    edit(view, charge)
    view |> form("#charge-cost-form", charge_cost: %{cost: "0"}) |> render_submit()
    assert has_element?(view, "#charge-cost-value-#{charge.id}", "¥0.00")
    assert Fleet.charging(user, car.id).stats.cost_count == 2

    edit(view, charge)
    view |> form("#charge-cost-form", charge_cost: %{cost: ""}) |> render_submit()
    assert has_element?(view, "#charge-cost-value-#{charge.id}", "未填写")
    assert Repo.get!(ChargingProcess, charge.id).cost == nil
    assert Fleet.charging(user, car.id).stats.cost_count == 1
  end

  test "rejects invalid precision, overflow and non-finite costs", %{
    current_user: user,
    charge: c
  } do
    for value <- ["abc", "0.001", "10000", "-10000", "NaN", "Infinity"] do
      assert {:error, %Ecto.Changeset{valid?: false}} =
               ChargeCosts.update(user, c, %{"cost" => value})

      assert Repo.get!(ChargingProcess, c.id).cost == nil
    end
  end

  test "shows input errors without losing the selected record", %{conn: conn, charge: charge} do
    {:ok, view, _} = live(conn, "/charging")
    edit(view, charge)
    render_submit(view, "save_cost", %{"charge_cost" => %{"cost" => "0.001"}})
    assert has_element?(view, "#charge-cost-errors", "金额最多保留两位小数")
    assert has_element?(view, "#charge-cost-form")
    assert Repo.get!(ChargingProcess, charge.id).cost == nil
  end

  @tag platform_role: :member
  test "prevents edits to an unbound vehicle", %{
    conn: conn,
    charge: charge,
    current_user: user
  } do
    {:ok, view, _} = live(conn, "/charging")
    render_click(view, "edit_cost", %{"id" => to_string(charge.id)})
    refute has_element?(view, "#charge-cost-form")
    assert {:error, :forbidden} = ChargeCosts.update(user, charge, %{"cost" => "25.00"})
    assert Repo.get!(ChargingProcess, charge.id).cost == nil
  end

  @tag platform_role: :member
  test "allows a bound user but rechecks access before saving", %{
    conn: conn,
    car: car,
    charge: charge,
    current_user: user
  } do
    binding = Repo.insert!(%UserCar{user_id: user.id, car_id: car.id})
    {:ok, view, _} = live(conn, "/charging")
    edit(view, charge)
    view |> form("#charge-cost-form", charge_cost: %{cost: "12.34"}) |> render_submit()
    assert Repo.get!(ChargingProcess, charge.id).cost == Decimal.new("12.34")

    edit(view, charge)
    Repo.delete!(binding)
    render_submit(view, "save_cost", %{"charge_cost" => %{"cost" => "99.00"}})
    refute has_element?(view, "#charge-cost-form")
    assert Repo.get!(ChargingProcess, charge.id).cost == Decimal.new("12.34")
  end

  test "does not overwrite a newer cost saved while the editor was open", %{
    conn: conn,
    charge: charge
  } do
    {:ok, view, _} = live(conn, "/charging")
    edit(view, charge)
    charge |> Ecto.Changeset.change(cost: Decimal.new("22.00")) |> Repo.update!()
    view |> form("#charge-cost-form", charge_cost: %{cost: "11.00"}) |> render_submit()
    assert has_element?(view, "#charge-cost-notice", "费用已被更新")
    assert has_element?(view, "#charge-cost-value-#{charge.id}", "¥22.00")
    assert Repo.get!(ChargingProcess, charge.id).cost == Decimal.new("22.00")
  end

  test "waits for charging to finish before accepting a final bill", %{
    conn: conn,
    car: car,
    current_user: user
  } do
    charge = charge_fixture(car, %{end_date: nil})
    {:ok, view, _} = live(conn, "/charging")
    assert has_element?(view, "#charge-cost-edit-#{charge.id}[disabled]")
    render_click(view, "edit_cost", %{"id" => to_string(charge.id)})
    refute has_element?(view, "#charge-cost-form")
    assert {:error, :in_progress} = ChargeCosts.update(user, charge, %{"cost" => "30"})
  end

  @tag platform_role: :member
  test "calculator rechecks grants, rounds once and preserves telemetry", c do
    path = "/charging/#{c.charge.id}/cost"
    assert {:error, {:redirect, %{to: "/charging"}}} = live(c.conn, path)
    binding = Repo.insert!(%UserCar{user_id: c.current_user.id, car_id: c.car.id})
    {:ok, view, _} = live(c.conn, path)
    params = %{"mode" => "per_kwh", "cost" => "0.2535", "fee" => "-0.25", "duration_min" => "101"}
    render_submit(view, "save", %{"charging_process" => params})
    loaded = Repo.get!(ChargingProcess, c.charge.id)
    assert loaded.cost == Decimal.new("2.29")
    assert loaded.duration_min == c.charge.duration_min
    Repo.delete!(binding)
    render_submit(view, "save", %{"charging_process" => %{"cost" => "12.00"}})
    assert_redirect(view, "/charging")
    assert Repo.get!(ChargingProcess, c.charge.id).cost == loaded.cost
  end

  test "manual cost editor rejects missing quantities and concurrent changes", c do
    incomplete =
      charge_fixture(c.car, %{
        duration_min: nil,
        charge_energy_added: nil,
        charge_energy_used: nil
      })

    {:ok, view, _} = live(c.conn, "/admin/charge-cost/#{incomplete.id}")

    for params <- [
          %{"mode" => "per_minute", "cost" => "4.5"},
          %{"mode" => "per_kwh", "cost" => "2.0"},
          %{"mode" => "other", "cost" => "100"},
          %{"cost" => "NaN"},
          %{"cost" => "1e100000000"},
          %{"cost" => %{"value" => "9"}}
        ] do
      render_submit(view, :save, %{"charging_process" => params})
      assert has_element?(view, "#bill-error")
      assert is_nil(Repo.get!(ChargingProcess, incomplete.id).cost)
    end

    incomplete |> Ecto.Changeset.change(cost: Decimal.new("4.00")) |> Repo.update!()
    render_submit(view, :save, %{"charging_process" => %{"cost" => "3.00"}})
    assert has_element?(view, "#bill-error", "已更改")
    assert Repo.get!(ChargingProcess, incomplete.id).cost == Decimal.new("4.00")
    view |> element("button[phx-click=read_latest]") |> render_click()
    assert has_element?(view, "#charging_process_cost[value='4.00']")
  end

  test "a reconnect can recover a visible inline draft without saving it", c do
    base = ChargeCosts.draft_base(c.charge)
    path = "/charging?car=#{c.car.id}"
    conn = put_connect_params(c.conn, %{"editing_charge" => to_string(c.charge.id)})
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#charge-cost-form[data-charge='#{c.charge.id}']")

    params = %{"bill_base" => base, "charge_cost" => %{"cost" => "31.20"}}
    render_change(view, :recover_cost, params)
    assert has_element?(view, "#charge-cost-form_cost[value='31.20']")
    assert is_nil(Repo.get!(ChargingProcess, c.charge.id).cost)

    c.charge |> Ecto.Changeset.change(cost: Decimal.new("22.10")) |> Repo.update!()
    {:ok, changed, _} = live(conn, path)
    render_change(changed, :recover_cost, params)
    assert has_element?(changed, "#charge-cost-notice", "断线期间")
    refute has_element?(changed, "#charge-cost-form")
    assert Repo.get!(ChargingProcess, c.charge.id).cost == Decimal.new("22.10")

    {:ok, hidden, _} = live(conn, path <> "&kind=unpriced")
    refute has_element?(hidden, "#charge-cost-form")
  end

  test "calculator restores rates and discounts and refuses a changed bill on reconnect", c do
    path = "/charging/#{c.charge.id}/cost"

    params = %{
      "bill_base" => ChargeCosts.draft_base(c.charge),
      "charging_process" => %{"mode" => "per_kwh", "cost" => "0.935", "fee" => "-1.00"}
    }

    {:ok, view, _} = live(c.conn, path)
    render_change(view, :recover_quote, params)
    assert has_element?(view, "#charging_process_cost[value='0.935']")
    assert has_element?(view, "#bill-fee[value='-1.00']")
    assert has_element?(view, "#bill-total", "8.35")
    assert is_nil(Repo.get!(ChargingProcess, c.charge.id).cost)

    c.charge |> Ecto.Changeset.change(cost: Decimal.new("12.10")) |> Repo.update!()
    {:ok, other, _} = live(c.conn, path)
    render_change(other, :recover_quote, params)
    assert has_element?(other, "#bill-error", "已更改")
    refute has_element?(other, ".bill-actions button[type=submit]")
    render_submit(other, :save, params)
    assert Repo.get!(ChargingProcess, c.charge.id).cost == Decimal.new("12.10")
  end

  test "notification expiry cannot clear a new draft", c do
    {:ok, view, _} = live(c.conn, "/charge-cost/#{c.charge.id}")
    render_submit(view, :save, %{"charging_process" => %{"cost" => "15.00"}})
    render_change(view, :quote, %{"charging_process" => %{"cost" => "14.30", "mode" => "total"}})
    send(view.pid, {:remove_notification, make_ref()})
    assert has_element?(view, "#charging_process_cost[value='14.30']")
    assert has_element?(view, "#bill-total", "14.30")
    assert Repo.get!(ChargingProcess, c.charge.id).cost == Decimal.new("15.00")
  end

  defp edit(view, charge) do
    view |> element("#charge-cost-edit-#{charge.id}") |> render_click()
    assert has_element?(view, "#charge-cost-form")
  end

  defp charge_fixture(car, attrs \\ %{}) do
    now = DateTime.utc_now()

    attrs =
      Map.merge(
        %{
          start_date: DateTime.add(now, -3600),
          end_date: DateTime.add(now, -1800),
          charge_energy_added: Decimal.new("8"),
          charge_energy_used: Decimal.new("10"),
          duration_min: 30,
          position: %{date: now, latitude: 0, longitude: 0, car_id: car.id}
        },
        attrs
      )

    %ChargingProcess{car_id: car.id}
    |> ChargingProcess.changeset(attrs)
    |> Repo.insert!()
  end
end
