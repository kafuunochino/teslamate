defmodule TeslaMate.Maps do
  @moduledoc "Saved map configuration, separate from session-backed global settings."

  import Ecto.Query
  alias TeslaMate.{Accounts, Repo}
  alias TeslaMate.Accounts.User
  alias TeslaMate.Maps.Settings

  def get_settings!, do: Repo.get!(Settings, 1)

  # Existing split installations retain their old setting until changed.
  # The single-container deployment never sends coordinates by default.
  def geocoding_enabled? do
    case Repo.one(from s in Settings, where: s.id == 1, select: {s.external_geocoding}) do
      {nil} ->
        not TeslaMate.Vehicles.ActivityWindow.configured?() and
          System.get_env("TESLAMATE_BUNDLED_FLEET") != "true"

      {true} ->
        true

      _ ->
        false
    end
  end

  def set_geocoding(%User{} = user, enabled) when is_boolean(enabled) do
    with true <- Accounts.authorized_admin?(user),
         {1, _} <-
           Repo.update_all(from(s in Settings, where: s.id == 1),
             set: [external_geocoding: enabled]
           ) do
      if enabled, do: TeslaMate.Repair.trigger_run()
      :ok
    else
      _ -> {:error, :forbidden}
    end
  end

  def set_geocoding(_, _), do: {:error, :forbidden}

  def preferences do
    settings = get_settings!()

    %{
      provider: settings.provider,
      has_amap_key: is_binary(settings.amap_key),
      has_amap_security_code: is_binary(settings.amap_security_code)
    }
  end

  def browser_config do
    case get_settings!() do
      %Settings{provider: :amap, amap_key: key} ->
        %{provider: "amap", key: key, service_host: "/_AMapService"}

      _ ->
        %{provider: "openstreetmap"}
    end
  end

  def update_settings(%User{id: id}, attrs) do
    if Accounts.admin?(Repo.get(User, id)) do
      Repo.transaction(fn ->
        current = from(s in Settings, where: s.id == 1, lock: "FOR UPDATE") |> Repo.one!()

        case current |> Settings.changeset(attrs) |> Repo.update() do
          {:ok, settings} -> settings
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end)
    else
      {:error, :forbidden}
    end
  end

  def update_settings(_, _attrs), do: {:error, :forbidden}
end
