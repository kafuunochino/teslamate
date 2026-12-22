defmodule TeslaMate.Repo.Migrations.AddCollectionHealth do
  use Ecto.Migration

  def change do
    alter table(:fleet_connections, prefix: "private") do
      add :reconnect_at, :utc_datetime_usec
    end

    # Only successful Fleet API summaries. A missing sample cannot mean sleep.
    create table(:fleet_status_samples, prefix: "private", primary_key: false) do
      add :car_id, references(:cars, prefix: "public", on_delete: :delete_all), primary_key: true
      add :observed_at, :utc_datetime_usec, primary_key: true
      add :state, :string, null: false
    end

    create constraint(:fleet_status_samples, :fleet_status_known,
             prefix: "private",
             check: "state IN ('online','asleep','offline')"
           )

    # A speed sample needs neither coordinates nor a TeslaMate drive ID.
    create table(:fleet_speed_samples, prefix: "private", primary_key: false) do
      add :car_id, references(:cars, prefix: "public", on_delete: :delete_all), primary_key: true
      add :measured_at, :utc_datetime_usec, primary_key: true
      add :kmh, :float, null: false
    end
  end
end
