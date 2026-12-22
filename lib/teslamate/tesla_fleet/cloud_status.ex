defmodule TeslaMate.TeslaFleet.CloudStatus do
  @moduledoc """
  Low-rate cloud inventory, independent of the detail collector and the UI.
  A successful status can close a window but can never open one. Never infer
  sleep from telemetry silence, timeouts, or a missing vehicle.
  """
  use GenServer
  import Ecto.Query
  alias TeslaMate.{Repo, TeslaFleet}
  alias TeslaMate.Accounts.{User, UserCar}
  alias TeslaMate.Log.Car
  alias TeslaMate.TeslaFleet.{Connection, MotionSubscription, Scopes}
  alias TeslaMate.Vehicles.ActivityWindow

  @interval 180
  @states ~w(asleep online offline)

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_) do
    Process.send_after(self(), :sample, 10_000)
    {:ok, %{}}
  end

  @impl true
  def handle_info(:sample, cooldowns) do
    cooldowns = sample(cooldowns)
    Process.send_after(self(), :sample, @interval * 1000)
    {:noreply, cooldowns}
  end

  defp eligible do
    from car in Car,
      join: settings in assoc(car, :settings),
      join: b in UserCar,
      on: b.car_id == car.id,
      join: u in User,
      on: u.id == b.user_id,
      join: c in Connection,
      on: c.authorized_by_id == u.id,
      where:
        settings.enabled and is_nil(car.account_archived_at) and
          u.status == :active and is_nil(u.deletion_scheduled_at) and
          is_nil(c.reconnect_at) and fragment("jsonb_exists(?, ?)", c.vehicles, car.vin)
  end

  def current?(user, grant, id, vin) do
    Repo.exists?(
      from [car, _, _, u, c] in eligible(),
        where:
          u.id == ^user.id and u.auth_version == ^user.auth_version and
            c.id == ^grant.id and c.updated_at == ^grant.updated_at and
            car.id == ^id and car.vin == ^vin
    )
  end

  @doc false
  def sample(cooldowns \\ %{}) do
    if ActivityWindow.smart?() do
      now = System.monotonic_time(:second)
      users = Repo.all(from [_, _, _, u, _] in eligible(), distinct: true, select: u)

      Enum.reduce(users, %{}, fn user, acc ->
        case cooldowns[user.id] do
          until when is_integer(until) and until > now ->
            Map.put(acc, user.id, until)

          _ ->
            case fetch(user) do
              {:error, :rate_limited} -> Map.put(acc, user.id, now + 900)
              _ -> acc
            end
        end
      end)
    else
      %{}
    end
  end

  defp fetch(user) do
    TeslaFleet.with_grant(user, fn grant ->
      with true <- "vehicle_device_data" in Scopes.effective(grant),
           {:ok, vehicles} <- TeslaFleet.inventory(grant) do
        at = DateTime.utc_now()
        # Recheck both the grant version and each binding after HTTP.
        cars =
          Repo.all(
            from [car, _, b, u, c] in eligible(),
              where:
                u.id == ^user.id and u.auth_version == ^user.auth_version and
                  c.id == ^grant.id and c.updated_at == ^grant.updated_at,
              select: {car.vin, {car.id, b.motion_requested_at}}
          )
          |> Map.new()

        for %{"vin" => vin, "state" => state} <- vehicles,
            state in @states,
            {id, _requested} <- [cars[vin]] do
          record(id, state, at)
          if state in ["asleep", "offline"], do: ActivityWindow.notify(id, :rest, at)
        end

        # Tesla allows one configuration request at a time. Do not
        # resubmit on a normal restart or after a user disables collection.
        Enum.reduce_while(vehicles, :ok, fn %{"vin" => vin}, _ ->
          case cars[vin] do
            {id, %DateTime{} = requested} ->
              case MotionSubscription.sync(user, grant, id, vin, requested) do
                {:error, :rate_limited} = error -> {:halt, error}
                _ -> {:cont, :ok}
              end

            _ ->
              {:cont, :ok}
          end
        end)
      end
    end)
  end

  def record(id, state, at) when state in @states do
    Repo.insert_all("fleet_status_samples", [%{car_id: id, observed_at: at, state: state}],
      prefix: "private",
      on_conflict: :nothing
    )

    TeslaMate.TeslaFleet.Motion.notify(id, "cloud")
  end

  # A full year can contain 175,200 samples. Return continuous periods
  # instead of copying every point into each LiveView. A missing check
  # ends the old period at its due time, even if the state did not change.
  def periods(id, since, until) do
    grace = @interval + 30
    earliest = DateTime.add(since, -grace)

    %{rows: rows} =
      Repo.query!(
        """
        WITH samples AS (
          SELECT state, observed_at,
                 lag(state) OVER w AS previous_state,
                 lag(observed_at) OVER w AS previous_at,
                 lead(observed_at, 1, $3) OVER w AS following_at
            FROM private.fleet_status_samples
           WHERE car_id = $1 AND observed_at >= $2 AND observed_at < $3
          WINDOW w AS (ORDER BY observed_at)
        ), spans AS (
          SELECT state, observed_at,
                 CASE WHEN following_at - observed_at > $4::int * interval '1 second'
                      THEN observed_at + $5::int * interval '1 second'
                      ELSE following_at END AS ends_at,
                 count(*) FILTER (WHERE previous_state IS DISTINCT FROM state
                                 OR observed_at - previous_at > $4::int * interval '1 second')
                   OVER (ORDER BY observed_at) AS band
            FROM samples
        )
        SELECT state, min(observed_at), max(ends_at)
          FROM spans GROUP BY band, state ORDER BY min(observed_at)
        """,
        [id, earliest, until, grace, @interval]
      )

    for [value, first, last] <- rows do
      %{
        state: %{"online" => :online, "asleep" => :asleep, "offline" => :offline}[value],
        start_date: DateTime.from_naive!(first, "Etc/UTC"),
        end_date: DateTime.from_naive!(last, "Etc/UTC")
      }
    end
  end
end
