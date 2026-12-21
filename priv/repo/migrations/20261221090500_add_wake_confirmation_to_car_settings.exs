defmodule TeslaMate.Repo.Migrations.AddWakeConfirmationToCarSettings do
  use Ecto.Migration

  def change do
    # NULL inherits the environment default on both new and existing cars.
    alter table(:car_settings) do
      add :wake_confirm_seconds, :smallint
    end

    create constraint(:car_settings, :car_settings_wake_confirm_seconds_valid,
             check: "wake_confirm_seconds BETWEEN 0 AND 600"
           )
  end
end
