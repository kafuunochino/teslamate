defmodule TeslaMate.Repo.Migrations.AddBatteryExtrema do
  use Ecto.Migration

  def up do
    # A voltage brick and a temperature module are different physical units.
    # Partial messages may arrive independently or out of order.
    create table(:battery_extrema, primary_key: false) do
      add :car_id, references(:cars, on_delete: :delete_all), primary_key: true
      add :measured_at, :utc_datetime_usec, primary_key: true
      add :kind, :string, primary_key: true
      add :number, :integer
      add :value, :float
    end

    create index(:battery_extrema, [:car_id, :kind, :number, :measured_at],
             where: "number IS NOT NULL AND value IS NOT NULL"
           )

    execute("""
    INSERT INTO battery_extrema(car_id, measured_at, kind, number, value)
    SELECT car_id, measured_at, regexp_replace(field, '^Num', ''),
        max(CASE WHEN field LIKE 'Num%' AND (data->>'value')::numeric BETWEEN 0 AND 2000
            THEN (data->>'value')::numeric::integer END),
        max(CASE WHEN field NOT LIKE 'Num%' THEN (data->>'value')::double precision END)
    FROM fleet_readings
    WHERE field IN ('BrickVoltageMin','BrickVoltageMax','ModuleTempMin','ModuleTempMax',
                    'NumBrickVoltageMin','NumBrickVoltageMax','NumModuleTempMin','NumModuleTempMax')
      AND jsonb_typeof(data->'value') = 'number' AND data->>'invalid' = 'false'
    GROUP BY 1,2,3
    """)
  end

  def down, do: drop(table(:battery_extrema))
end
