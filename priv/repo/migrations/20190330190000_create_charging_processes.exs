defmodule TeslaMate.Repo.Migrations.CreateChargingProcesses do
  use Ecto.Migration

  def change do
    create table(:charging_processes) do
      # Originally nullable. Migration 20211022103654 applies NOT NULL.
      # Leave out the historic misspelled option rejected by Ecto SQL 3.15.
      add(:start_date, :utc_datetime)
      add(:end_date, :utc_datetime)
      add(:charge_energy_added, :float)
      add(:start_soc, :float)
      add(:end_soc, :float)
      add(:start_battery_level, :integer)
      add(:end_battery_level, :integer)
      add(:calculated_max_range, :integer)
      add(:duration_min, :integer)
      add(:outside_temp_avg, :float)

      add(:car_id, references(:cars), null: false)
      add(:position_id, references(:positions), null: false)
    end
  end
end
