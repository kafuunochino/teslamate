defmodule TeslaMate.Repo.Migrations.AddTireTrends do
  use Ecto.Migration

  def change do
    create table(:fleet_tire_samples, prefix: "private", primary_key: false) do
      add :car_id, references(:cars, prefix: "public", on_delete: :delete_all), primary_key: true
      add :field, :text, primary_key: true
      add :measured_at, :utc_datetime_usec, primary_key: true
      add :value, :float
    end

    create constraint(:fleet_tire_samples, :tire_sample_known,
             prefix: "private",
             check: """
             field IN ('TpmsPressureFl','TpmsPressureFr','TpmsPressureRl','TpmsPressureRr')
               AND (value IS NULL OR value BETWEEN 0 AND 20)
             """
           )

    execute(
      """
      INSERT INTO private.fleet_tire_samples (car_id, field, measured_at, value)
      SELECT car_id, field, measured_at, v::double precision
      FROM (
        SELECT car_id, field, measured_at,
          CASE WHEN jsonb_typeof(data->'value') = 'number' AND data->>'invalid' = 'false'
               THEN (data->>'value')::numeric END AS v
        FROM public.fleet_readings
        WHERE field IN ('TpmsPressureFl','TpmsPressureFr','TpmsPressureRl','TpmsPressureRr')
      ) AS actual WHERE v BETWEEN 0 AND 20
      ON CONFLICT DO NOTHING
      """,
      "SELECT 1"
    )

    create index(:positions, [:car_id, :date, :id],
             where: """
             tpms_pressure_fl IS NOT NULL OR tpms_pressure_fr IS NOT NULL
             OR tpms_pressure_rl IS NOT NULL OR tpms_pressure_rr IS NOT NULL
             """,
             include: [:tpms_pressure_fl, :tpms_pressure_fr, :tpms_pressure_rl, :tpms_pressure_rr],
             name: :positions_tire_samples_index
           )
  end
end
