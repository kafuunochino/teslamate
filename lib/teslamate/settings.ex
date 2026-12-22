defmodule TeslaMate.Settings do
  @moduledoc """
  The Settings context.
  """

  import Ecto.Query, warn: false
  alias TeslaMate.Repo

  alias __MODULE__.{GlobalSettings, CarSettings}
  alias TeslaMate.{Log, Locations, Vehicles}
  alias TeslaMate.Log.Car

  def get_global_settings! do
    case Repo.all(GlobalSettings) do
      [settings] -> settings
      _ -> raise "settings table is corrupted"
    end
  end

  def get_car_settings do
    from(s in CarSettings, order_by: s.id, preload: [:car])
    |> Repo.all()
  end

  def get_car_settings!(%Car{settings_id: id}) do
    CarSettings
    |> Repo.get!(id)
    |> Repo.preload(:car)
  end

  def update_global_settings(%GlobalSettings{} = pre, attrs) do
    Repo.transaction(
      fn ->
        with {:ok, post} <- pre |> GlobalSettings.changeset(attrs) |> Repo.update(),
             :ok <- on_range_change(pre, post),
             :ok <- on_language_change(pre, post) do
          post
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end,
      timeout: 60_000
    )
  end

  def update_car_settings(%CarSettings{car: %Car{}} = pre, attrs) do
    # Do not restart the fleet from inside a transaction. Other collectors
    # keep their sleep windows and open drives intact.
    with {:ok, post} <- pre |> collector_changeset(attrs) |> Repo.update(returning: true) do
      if pre.enabled != post.enabled do
        Vehicles.sync_settings(pre.car)

        if post.enabled,
          do: TeslaMate.TeslaFleet.MotionSubscription.request(pre.car.id),
          else: TeslaMate.TeslaFleet.MotionSubscription.cancel(pre.car.id)

        TeslaMate.TeslaFleet.Activity.record(
          pre.car.id,
          if(post.enabled, do: "collector_on", else: "collector_off"),
          "local"
        )
      end

      :ok = broadcast(pre.car, post)
      {:ok, post}
    end
  end

  def change_global_settings(%GlobalSettings{} = settings, attrs \\ %{}) do
    GlobalSettings.changeset(settings, attrs)
  end

  def change_car_settings(%CarSettings{} = car_settings, attrs \\ %{}) do
    collector_changeset(car_settings, attrs)
  end

  defp collector_changeset(%CarSettings{car: %Car{fleet_api: true}} = settings, attrs) do
    settings
    |> CarSettings.changeset(attrs)
    |> Ecto.Changeset.put_change(:use_streaming_api, false)
  end

  defp collector_changeset(settings, attrs), do: CarSettings.changeset(settings, attrs)

  def topic(%Car{id: id}), do: inspect(CarSettings) <> to_string(id)

  def subscribe_to_changes(car) do
    Phoenix.PubSub.subscribe(TeslaMate.PubSub, topic(car))
  end

  defp on_range_change(%GlobalSettings{preferred_range: pf}, %GlobalSettings{preferred_range: pf}) do
    :ok
  end

  defp on_range_change(%GlobalSettings{}, %GlobalSettings{} = new) do
    Log.recalculate_efficiencies(new)
  end

  defp on_language_change(%GlobalSettings{language: l}, %GlobalSettings{language: l}) do
    :ok
  end

  defp on_language_change(%GlobalSettings{}, %GlobalSettings{language: lang}) do
    Locations.refresh_addresses(lang)
  end

  defp broadcast(car, settings) do
    Phoenix.PubSub.broadcast(TeslaMate.PubSub, topic(car), settings)
  rescue
    _ -> :ok
  end
end
