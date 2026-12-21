defmodule TeslaMate.RepairTest do
  use TeslaMate.DataCase
  import Mock

  alias TeslaMate.{Locations, Log, Repair}
  alias TeslaMate.Log.{Drive, ChargingProcess}
  alias TeslaMate.Locations.Address

  setup do
    car = car(101)
    start = position(car, 31)
    finish = position(car, 32)
    previous = address(1000)
    resolved = address(1001)

    drive =
      Repo.insert!(%Drive{
        car_id: car.id,
        start_date: start.date,
        start_position_id: start.id,
        start_address_id: previous.id,
        end_position_id: finish.id,
        distance: 19.5
      })

    charge =
      Repo.insert!(%ChargingProcess{
        car_id: car.id,
        position_id: position(car, 32).id,
        start_date: finish.date,
        cost: Decimal.new("22.66")
      })

    %{drive: drive, charge: charge, start: start, finish: finish, resolved: resolved}
  end

  test "only missing fields are filled and identical coordinates are looked up once per batch",
       ctx do
    with_mock Locations, find_address: fn _ -> {:ok, ctx.resolved} end do
      run_batch()
      assert_called_exactly(Locations.find_address(:_), 1)
      assert Repo.get!(Drive, ctx.drive.id) == %{ctx.drive | end_address_id: ctx.resolved.id}

      assert Repo.get!(ChargingProcess, ctx.charge.id) == %{
               ctx.charge
               | address_id: ctx.resolved.id
             }
    end
  end

  test "unresolved coordinates preserve both history and the existing address", ctx do
    with_mock Locations, find_address: fn _ -> {:error, {:geocoding_failed, :unknown}} end do
      run_batch()
      assert_called_exactly(Locations.find_address(:_), 1)
      assert Repo.get!(Drive, ctx.drive.id) == ctx.drive
      assert Repo.get!(ChargingProcess, ctx.charge.id) == ctx.charge
    end
  end

  test "a late reply cannot overwrite a saved address or a changed charging location", ctx do
    saved = ctx.drive.start_address_id
    other_position = ctx.start.id

    with_mock Locations,
      find_address: fn _ ->
        Repo.update_all(Drive, set: [end_address_id: saved])
        Repo.update_all(ChargingProcess, set: [position_id: other_position])
        {:ok, ctx.resolved}
      end do
      run_batch()
      assert Repo.get!(Drive, ctx.drive.id).end_address_id == saved
      assert Repo.get!(ChargingProcess, ctx.charge.id).address_id == nil
    end
  end

  test "a mismatched legacy vehicle link never reaches the geocoder", ctx do
    foreign = position(car(102), 50)
    Repo.update_all(Drive, set: [end_position_id: foreign.id])
    Repo.update_all(ChargingProcess, set: [position_id: foreign.id])

    with_mock Locations, find_address: fn _ -> {:ok, ctx.resolved} end do
      run_batch()
      assert_called_exactly(Locations.find_address(:_), 0)
    end
  end

  defp run_batch do
    pid = start_supervised!({Repair, lookup_delay: 0})
    :sys.get_state(pid)
  end

  defp car(id) do
    {:ok, car} = Log.create_car(%{eid: id, vid: id, vin: "repair-#{id}"})
    car
  end

  defp position(car, lat) do
    {:ok, p} =
      Log.insert_position(car, %{latitude: lat, longitude: 121, date: DateTime.utc_now()})

    p
  end

  defp address(id) do
    Repo.insert!(%Address{
      display_name: "Address #{id}",
      latitude: Decimal.new(32),
      longitude: Decimal.new(121),
      osm_type: "way",
      osm_id: id,
      raw: %{}
    })
  end

  test "disabled external lookup skips the entire historical backfill", ctx do
    Repo.update_all(TeslaMate.Maps.Settings, set: [external_geocoding: false])

    with_mock Locations, find_address: fn _ -> flunk("unexpected lookup") end do
      run_batch()
      assert_called_exactly(Locations.find_address(:_), 0)
    end

    assert Repo.get!(Drive, ctx.drive.id) == ctx.drive
    assert Repo.get!(ChargingProcess, ctx.charge.id) == ctx.charge
  end
end
