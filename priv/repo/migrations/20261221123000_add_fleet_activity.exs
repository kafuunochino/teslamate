defmodule TeslaMate.Repo.Migrations.AddFleetActivity do
  use Ecto.Migration

  def change do
    # A one-time opt-in for installations switching from legacy polling to
    # passive reception. Never reset a subsequent choice on container restart.
    if System.get_env("TESLAMATE_PASSIVE_ON_UPGRADE") == "true" do
      execute("UPDATE car_settings SET enabled = FALSE WHERE enabled", "SELECT 1")
    end

    create table(:fleet_events, prefix: "private", primary_key: false) do
      add :car_id, references(:cars, prefix: "public", on_delete: :delete_all), primary_key: true
      add :occurred_at, :utc_datetime_usec, primary_key: true
      add :kind, :string, primary_key: true
      add :source, :string, null: false
    end

    create table(:fleet_actions, prefix: "private") do
      add :user_id, references(:users, prefix: "private", on_delete: :delete_all), null: false
      add :car_id, references(:cars, prefix: "public", on_delete: :delete_all)
      add :nonce_hash, :binary, null: false
      add :operation, :string, null: false
      add :state, :string, null: false
      add :reason, :string
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:fleet_actions, [:nonce_hash], prefix: "private")
    create index(:fleet_actions, [:car_id, :inserted_at], prefix: "private")
    create index(:fleet_actions, [:user_id, :inserted_at], prefix: "private")
  end
end
