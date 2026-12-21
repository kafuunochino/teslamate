defmodule TeslaMate.Locations do
  @moduledoc """
  The Locations context.
  """

  require Logger

  import Ecto.Query, warn: false
  import TeslaMate.CustomExpressions

  alias __MODULE__.{Address, GeoFence}
  alias TeslaMate.Log.{Drive, ChargingProcess}
  alias TeslaMate.Settings.GlobalSettings
  alias TeslaMate.{Repo, Settings}
  alias TeslaMate.Accounts.{User, UserCar}

  ## Address

  def create_address(attrs \\ %{}) do
    %Address{}
    |> Address.changeset(attrs)
    |> Repo.insert()
  end

  def update_address(%Address{} = address, attrs) do
    address
    |> Address.changeset(attrs)
    |> Repo.update()
  end

  @geocoder (case Mix.env() do
               :test -> GeocoderMock
               _ -> TeslaMate.Locations.Geocoder
             end)

  def find_address(position) do
    if TeslaMate.Maps.geocoding_enabled?(),
      do: reverse_geocode(position),
      else: {:error, :geocoding_disabled}
  end

  defp reverse_geocode(%{latitude: lat, longitude: lng}) do
    %GlobalSettings{language: lang} = Settings.get_global_settings!()

    case @geocoder.reverse_lookup(lat, lng, lang) do
      {:ok, %{osm_id: id, osm_type: type} = attrs} ->
        case Repo.get_by(Address, osm_id: id, osm_type: type) do
          %Address{} = address -> {:ok, address}
          nil -> create_address(attrs)
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  def refresh_addresses(lang) do
    if TeslaMate.Maps.geocoding_enabled?(), do: refresh_enabled(lang), else: :ok
  end

  defp refresh_enabled(lang) do
    Address
    |> Repo.all()
    |> Enum.chunk_every(50)
    |> Enum.with_index()
    |> Enum.each(fn {addresses, i} ->
      if i > 0, do: Process.sleep(1500)

      {:ok, attrs} = @geocoder.details(addresses, lang)

      addresses
      |> merge_addresses(attrs)
      |> Enum.each(fn
        {%Address{osm_type: "unknown"}, _attrs} ->
          :ignore

        {%Address{} = address, attrs} when is_map(attrs) ->
          attrs =
            Map.take(attrs, [
              :city,
              :country,
              :county,
              :display_name,
              :neighbourhood,
              :state,
              :state_district
            ])

          {:ok, _} = update_address(address, attrs)

        {%Address{osm_id: id, osm_type: type} = address, nil} ->
          case @geocoder.reverse_lookup(address.latitude, address.longitude, lang) do
            {:ok, %{osm_id: ^id, osm_type: ^type} = attrs} ->
              attrs =
                Map.take(attrs, [
                  :city,
                  :country,
                  :county,
                  :display_name,
                  :neighbourhood,
                  :state,
                  :state_district
                ])

              {:ok, _} = update_address(address, attrs)

            {:ok, _} ->
              Logger.warning("Address identifier changed, skipping refresh")

            {:error, _} ->
              Logger.warning("Address lookup unavailable, skipping refresh")
          end

          Process.sleep(1500)
      end)
    end)
  rescue
    e in MatchError ->
      Logger.error("Address refresh failed")
      {:error, with({:error, reason} <- e.term, do: reason)}
  end

  defp merge_addresses(addresses, attrs) do
    addresses =
      Enum.reduce(addresses, %{}, fn %Address{osm_id: id, osm_type: type} = address, acc ->
        Map.put(acc, {type, id}, {address, nil})
      end)

    attrs
    |> Enum.reduce(addresses, fn %{osm_id: id, osm_type: type} = attrs, acc ->
      Map.update!(acc, {type, id}, fn {address, nil} -> {address, attrs} end)
    end)
    |> Map.values()
  end

  defp apply_geofence(%GeoFence{latitude: lat, longitude: lng, radius: r} = geofence, opts \\ []) do
    except_id = Keyword.get(opts, :except) || -1
    args = [lat, lng, r, except_id, geofence.user_id]

    q = fn module, geofence_field, position_field ->
      """
        UPDATE #{module.__schema__(:source)} m
        SET #{geofence_field} = (
          SELECT id
          FROM geofences g
          WHERE
            earth_box(ll_to_earth(g.latitude, g.longitude), g.radius) @> ll_to_earth(p.latitude, p.longitude) AND
            earth_distance(ll_to_earth(g.latitude, g.longitude), ll_to_earth(p.latitude, p.longitude)) < g.radius AND
            g.id != $4 AND g.user_id IS NOT DISTINCT FROM $5::bigint
          ORDER BY
            earth_distance(ll_to_earth(g.latitude, g.longitude), ll_to_earth(p.latitude, p.longitude)) ASC, g.id
          LIMIT 1
        )
        FROM positions p
        WHERE
          m.#{position_field} = p.id AND
          (EXISTS (SELECT 1 FROM private.user_cars uc WHERE uc.car_id = m.car_id AND uc.user_id = $5::bigint)
           OR ($5::bigint IS NULL AND NOT EXISTS (SELECT 1 FROM private.user_cars uc WHERE uc.car_id = m.car_id))) AND
          earth_box(ll_to_earth($1::numeric, $2::numeric), $3) @> ll_to_earth(p.latitude, p.longitude) AND
          earth_distance(ll_to_earth($1::numeric, $2::numeric), ll_to_earth(p.latitude, p.longitude)) < $3
      """
    end

    Drive |> q.(:start_geofence_id, :start_position_id) |> Repo.query!(args)
    Drive |> q.(:end_geofence_id, :end_position_id) |> Repo.query!(args)
    ChargingProcess |> q.(:geofence_id, :position_id) |> Repo.query!(args)

    :ok
  end

  ## GeoFence

  def list_geofences(%User{} = user) do
    GeoFence |> owned_geofences(user) |> order_by([g], asc: g.name) |> Repo.all()
  end

  def get_geofence(%User{} = user, id) do
    GeoFence
    |> owned_geofences(user)
    |> where([g], g.id == ^Repo.parse_id(id, :integer))
    |> Repo.one()
  end

  def create_geofence(%User{} = user, attrs),
    do: save_geofence(user, %GeoFence{}, attrs, false)

  def update_geofence(%User{} = user, %GeoFence{id: id} = fence, attrs) when not is_nil(id),
    do: save_geofence(user, fence, attrs, false)

  @doc "Apply a place and optional retroactive pricing under the same owner lock."
  def save_geofence(%User{} = user, %GeoFence{id: id}, attrs, price_missing?) do
    owned_transaction(user, fn current ->
      result =
        if is_nil(id) do
          with {:ok, fence} <-
                 %GeoFence{user_id: current.id} |> GeoFence.changeset(attrs) |> Repo.insert(),
               :ok <- apply_geofence(fence) do
            {:ok, fence}
          end
        else
          current |> owned_geofence!(id) |> update_geofence(attrs)
        end

      with {:ok, fence} <- result,
           :ok <- if(price_missing?, do: calculate_charge_costs(fence), else: :ok) do
        fence
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  def delete_geofence(%User{} = user, id) do
    owned_transaction(user, fn current ->
      case delete_geofence(owned_geofence!(current, id)) do
        {:ok, result} -> result
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  def calculate_charge_costs(%User{} = user, %GeoFence{id: id}) do
    case owned_transaction(user, fn current ->
           calculate_charge_costs(owned_geofence!(current, id))
         end) do
      {:ok, result} -> result
      error -> error
    end
  end

  defp owned_geofences(query, user) do
    from g in query,
      join: u in User,
      on: u.id == g.user_id,
      where: g.user_id == ^user.id and u.status == :active
  end

  defp owned_geofence!(user, id) do
    case GeoFence
         |> owned_geofences(user)
         |> where([g], g.id == ^Repo.parse_id(id, :integer))
         |> lock("FOR UPDATE")
         |> Repo.one() do
      nil -> Repo.rollback(:forbidden)
      geofence -> geofence
    end
  end

  defp owned_transaction(user, fun) do
    Repo.transaction(fn ->
      current =
        Repo.one(
          from u in User, where: u.id == ^user.id and u.status == :active, lock: "FOR UPDATE"
        )

      if is_nil(current), do: Repo.rollback(:forbidden)
      fun.(current)
    end)
  end

  def latest_owned_position(user) do
    ids =
      from b in UserCar,
        join: u in User,
        on: u.id == b.user_id,
        where: b.user_id == ^user.id and u.status == :active,
        select: b.car_id

    Repo.one(
      from p in TeslaMate.Log.Position,
        where: p.car_id in subquery(ids),
        order_by: [desc: p.date, desc: p.id],
        limit: 1
    )
  end

  # Re-evaluate labels when an administrator assigns a previously unbound car.
  # This prevents the previous owner's private place names following the car.
  def refresh_car_geofences(car_id) do
    for {table, field, position} <- [
          {"drives", "start_geofence_id", "start_position_id"},
          {"drives", "end_geofence_id", "end_position_id"},
          {"charging_processes", "geofence_id", "position_id"}
        ] do
      Repo.query!(
        """
        UPDATE #{table} m SET #{field} = (
          SELECT g.id FROM public.geofences g JOIN private.user_cars b ON b.user_id = g.user_id
          WHERE b.car_id = m.car_id
            AND earth_box(ll_to_earth(g.latitude, g.longitude), g.radius) @> ll_to_earth(p.latitude, p.longitude)
            AND earth_distance(ll_to_earth(g.latitude, g.longitude), ll_to_earth(p.latitude, p.longitude)) < g.radius
          ORDER BY earth_distance(ll_to_earth(g.latitude, g.longitude), ll_to_earth(p.latitude, p.longitude)), g.id LIMIT 1
        ) FROM positions p WHERE m.car_id = $1 AND m.#{position} = p.id
        """,
        [car_id]
      )
    end

    :ok
  end

  def list_geofences do
    GeoFence
    |> order_by([g], fragment("? COLLATE \"C\" ASC", g.name))
    |> Repo.all()
  end

  def get_geofence!(id) do
    Repo.get!(GeoFence, id)
  end

  def find_geofence(%{latitude: _, longitude: _} = point) do
    user_id =
      if car_id = Map.get(point, :car_id),
        do: Repo.one(from b in UserCar, where: b.car_id == ^car_id, select: b.user_id)

    query =
      if user_id,
        do: from(g in GeoFence, where: g.user_id == ^user_id),
        else: from(g in GeoFence, where: is_nil(g.user_id))

    query
    |> select([:id, :name, :user_id])
    |> where([geofence], within_geofence?(point, geofence, :left))
    |> order_by([geofence], asc: distance(geofence, point), asc: geofence.id)
    |> limit(1)
    |> Repo.one()
  end

  def create_geofence(attrs) do
    Repo.transaction(fn ->
      with {:ok, geofence} <- %GeoFence{} |> GeoFence.changeset(attrs) |> Repo.insert(),
           :ok <- apply_geofence(geofence) do
        geofence
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  def update_geofence(%GeoFence{id: id} = geofence, attrs) do
    Repo.transaction(fn ->
      with :ok <- apply_geofence(geofence, except: id),
           {:ok, geofence} <- geofence |> GeoFence.changeset(attrs) |> Repo.update(),
           :ok <- apply_geofence(geofence) do
        geofence
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  def delete_geofence(%GeoFence{id: id} = geofence) do
    Repo.transaction(fn ->
      with :ok <- apply_geofence(geofence, except: id),
           {:ok, geofence} <- Repo.delete(geofence) do
        geofence
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  def change_geofence(%GeoFence{} = geofence, attrs \\ %{}) do
    GeoFence.changeset(geofence, attrs)
  end

  alias TeslaMate.Log.ChargingProcess

  @doc "Completed sessions at places owned by this account, limited to its currently bound cars."
  def geofence_charging(%User{} = user) do
    Repo.all(
      from c in ChargingProcess,
        join: g in assoc(c, :geofence),
        join: b in UserCar,
        on: b.user_id == g.user_id and b.car_id == c.car_id,
        join: u in User,
        on: u.id == b.user_id,
        where: u.id == ^user.id and u.status == :active and not is_nil(c.end_date),
        group_by: c.geofence_id,
        select:
          {c.geofence_id,
           %{
             count: count(c.id),
             priced: count(c.cost),
             total: sum(c.cost),
             last: max(c.start_date)
           }}
    )
    |> Map.new()
  end

  def count_charging_processes_without_costs(%{latitude: _, longitude: _, radius: _} = geofence) do
    Repo.one(
      from c in ChargingProcess,
        select: count(),
        join: p in assoc(c, :position),
        where: is_nil(c.cost) and within_geofence?(p, geofence, :right),
        where:
          fragment(
            "EXISTS (SELECT 1 FROM private.user_cars uc WHERE uc.car_id = ? AND uc.user_id = ?) OR (?::bigint IS NULL AND NOT EXISTS (SELECT 1 FROM private.user_cars uc WHERE uc.car_id = ?))",
            c.car_id,
            ^Map.get(geofence, :user_id),
            ^Map.get(geofence, :user_id),
            c.car_id
          )
    )
  end

  def calculate_charge_costs(%GeoFence{id: id}) do
    query = """
    UPDATE charging_processes cp
    SET cost = (
      SELECT
        CASE WHEN g.session_fee IS NULL AND g.cost_per_unit IS NULL THEN
               NULL
             WHEN g.billing_type = 'per_kwh' THEN
               COALESCE(g.session_fee, 0) +
               COALESCE(g.cost_per_unit * GREATEST(c.charge_energy_used, c.charge_energy_added), 0)
             WHEN g.billing_type = 'per_minute' THEN
               COALESCE(g.session_fee, 0) +
               COALESCE(g.cost_per_unit * c.duration_min, 0)
        END
      FROM charging_processes c
      JOIN geofences g ON g.id = c.geofence_id
      WHERE cp.id = c.id
    )
    WHERE cp.geofence_id = $1 AND cp.cost IS NULL AND EXISTS (
      SELECT 1 FROM public.geofences g WHERE g.id = $1 AND (
        EXISTS (SELECT 1 FROM private.user_cars uc WHERE uc.car_id = cp.car_id AND uc.user_id = g.user_id)
        OR (g.user_id IS NULL AND NOT EXISTS (SELECT 1 FROM private.user_cars uc WHERE uc.car_id = cp.car_id))
      )
    );
    """

    with {:ok, %Postgrex.Result{num_rows: _}} <- Repo.query(query, [id]) do
      :ok
    end
  end
end
