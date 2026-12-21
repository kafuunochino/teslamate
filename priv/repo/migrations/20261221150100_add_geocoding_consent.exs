defmodule TeslaMate.Repo.Migrations.AddGeocodingConsent do
  use Ecto.Migration

  def change do
    alter table(:map_settings, prefix: "private") do
      add :external_geocoding, :boolean
    end
  end
end
