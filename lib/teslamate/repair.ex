defmodule TeslaMate.Repair do
  use GenServer

  require Logger
  import Ecto.Query

  alias TeslaMate.Log.{Drive, ChargingProcess}
  alias TeslaMate.Locations.Address
  alias TeslaMate.{Repo, Locations}

  defmodule State do
    defstruct [:limit, :interval, :lookup_delay]
  end

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def trigger_run, do: GenServer.cast(__MODULE__, :repair)

  @impl true
  def init(opts) do
    state = %State{
      limit: Keyword.get(opts, :limit, 5000),
      interval: Keyword.get(opts, :interval, :timer.hours(1)),
      lookup_delay: Keyword.get(opts, :lookup_delay, 1500)
    }

    {:ok, state, {:continue, :repair}}
  end

  @impl true
  def handle_continue(:repair, state) do
    if TeslaMate.Maps.geocoding_enabled?(), do: repair(state)
    {:noreply, state, state.interval}
  end

  defp repair(%State{limit: limit} = state) do
    # A batch can take hours. Start the next interval after it finishes, and
    # coalesce import notifications that arrived while a lookup was in flight.
    drives =
      from(d in Drive,
        join: sp in assoc(d, :start_position),
        join: ep in assoc(d, :end_position),
        where: sp.car_id == d.car_id and ep.car_id == d.car_id,
        where: is_nil(d.start_address_id) or is_nil(d.end_address_id),
        order_by: [desc: d.id],
        select:
          {struct(d, [:id, :car_id, :start_address_id, :end_address_id]),
           map(sp, [:id, :latitude, :longitude]), map(ep, [:id, :latitude, :longitude])},
        limit: ^limit
      )
      |> Repo.all()
      |> Stream.flat_map(fn {drive, start, finish} ->
        [
          {drive, :start_address_id, :start_position_id, start},
          {drive, :end_address_id, :end_position_id, finish}
        ]
      end)

    charges =
      from(c in ChargingProcess,
        join: p in assoc(c, :position),
        where: p.car_id == c.car_id and is_nil(c.address_id),
        order_by: [desc: c.id],
        select: {struct(c, [:id, :car_id, :address_id]), map(p, [:id, :latitude, :longitude])},
        limit: ^limit
      )
      |> Repo.all()
      |> Stream.map(fn {charge, position} ->
        {charge, :address_id, :position_id, position}
      end)

    Stream.concat(drives, charges)
    |> Stream.filter(fn {row, address_key, _, _} -> is_nil(Map.fetch!(row, address_key)) end)
    |> Enum.reduce_while(%{}, fn {row, address_key, position_key, position}, cache ->
      key = {position.latitude, position.longitude}

      case Map.get_lazy(cache, key, fn -> lookup(position, state.lookup_delay) end) do
        :blown ->
          {:halt, cache}

        :error ->
          {:cont, Map.put(cache, key, :error)}

        {:ok, address_id} = result ->
          fill_address(row, {address_key, address_id}, {position_key, position.id})
          {:cont, Map.put(cache, key, result)}
      end
    end)
  end

  @impl true
  def handle_cast(:repair, state), do: {:noreply, state, 0}

  @impl true
  def handle_info(:timeout, state), do: {:noreply, state, {:continue, :repair}}

  def handle_info(_msg, state) do
    Logger.warning("Unexpected message in address repair")
    {:noreply, state, state.interval}
  end

  # A newer address or a corrected trip endpoint must survive an in-flight lookup.
  defp fill_address(%schema{} = row, {address_key, _} = entry, {position_key, position_id}) do
    from(record in schema,
      where: record.id == ^row.id and record.car_id == ^row.car_id,
      where: field(record, ^position_key) == ^position_id,
      where: is_nil(field(record, ^address_key))
    )
    |> Repo.update_all(set: [entry])
  end

  defp lookup(position, delay) do
    case :fuse.ask(:addr_fuse, :sync) do
      :ok ->
        Process.sleep(delay)

        case Locations.find_address(position) do
          {:error, :geocoding_disabled} ->
            :blown

          {:error, {:geocoding_failed, _reason}} ->
            :error

          {:error, _reason} ->
            :fuse.melt(:addr_fuse)
            Logger.warning("Address lookup failed, leaving existing history unchanged")
            :error

          {:ok, %Address{id: id}} ->
            {:ok, id}
        end

      :blown ->
        :blown

      {:error, :not_found} ->
        :fuse.install(
          :addr_fuse,
          {{:standard, 5, :timer.minutes(3)}, {:reset, :timer.minutes(15)}}
        )

        lookup(position, delay)
    end
  end
end
