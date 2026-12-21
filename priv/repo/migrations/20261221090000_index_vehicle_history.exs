defmodule TeslaMate.Repo.Migrations.IndexVehicleHistory do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # New indexes can be built while an existing installation is collecting data.
  # Keep the original indexes so a previous release can still use this database.
  def change do
    for table <- [:drives, :charging_processes, :states, :updates] do
      create_if_not_exists(index(table, [:car_id, :start_date, :id], concurrently: true))
    end
  end
end
