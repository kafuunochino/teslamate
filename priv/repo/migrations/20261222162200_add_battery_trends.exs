defmodule TeslaMate.Repo.Migrations.AddBatteryTrends do
  use Ecto.Migration

  def change do
    create table(:fleet_battery_samples, prefix: "private", primary_key: false) do
      add :car_id, references(:cars, prefix: "public", on_delete: :delete_all), primary_key: true
      add :field, :text, primary_key: true
      add :measured_at, :utc_datetime_usec, primary_key: true
      # An explicit invalid sample breaks a line even if valid readings surround it.
      add :value, :float
    end

    create constraint(:fleet_battery_samples, :battery_sample_known,
             prefix: "private",
             check: """
             (field = 'InsideTemp' AND (value IS NULL OR value BETWEEN -100 AND 250))
             OR (field = 'PackVoltage' AND (value IS NULL OR value BETWEEN 0 AND 1500))
             """
           )

    # The old latest-value cache retains only one reading for each signal.
    # Preserve its actual time. A charger voltage is not a pack voltage.
    execute(
      """
      INSERT INTO private.fleet_battery_samples (car_id, field, measured_at, value)
      SELECT car_id, field, measured_at, v::double precision
      FROM (
        SELECT car_id, field, measured_at,
          CASE WHEN jsonb_typeof(data->'value') = 'number' AND data->>'invalid' = 'false'
               THEN (data->>'value')::numeric END AS v
        FROM public.fleet_readings WHERE field IN ('InsideTemp','PackVoltage')
      ) AS actual
      WHERE (field = 'InsideTemp' AND v BETWEEN -100 AND 250)
         OR (field = 'PackVoltage' AND v BETWEEN 0 AND 1500)
      ON CONFLICT DO NOTHING
      """,
      "SELECT 1"
    )

    # Most streaming positions have no cabin sample. Avoid loading location
    # columns or scanning years of unrelated GPS points for a temperature graph.
    create index(:positions, [:car_id, :date, :id],
             where: "inside_temp IS NOT NULL",
             include: [:inside_temp],
             name: :positions_cabin_samples_index
           )

    # A module number can arrive without a temperature. Only an explicit
    # invalid reading breaks a line, never a stand-alone number.
    alter table(:battery_extrema) do
      add :invalid, :boolean, null: false, default: false
    end

    create index(:battery_extrema, [:car_id, :kind, :measured_at],
             where: "value IS NOT NULL OR invalid",
             include: [:value],
             name: :battery_temperature_samples_index
           )
  end
end
