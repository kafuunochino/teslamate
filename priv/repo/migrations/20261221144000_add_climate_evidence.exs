defmodule TeslaMate.Repo.Migrations.AddClimateEvidence do
  use Ecto.Migration

  def up do
    alter table(:fleet_events, prefix: "private") do
      add :detail, :map
    end

    # The snapshot only retains the latest reading per field. An earlier event
    # must never inherit the arrival time of a more recent packet.
    execute("""
    UPDATE private.fleet_events e
    SET detail = jsonb_build_object('received_at', r.received_at AT TIME ZONE 'UTC')
    FROM public.fleet_readings r
    WHERE e.car_id = r.car_id AND e.occurred_at = r.measured_at
      AND r.field = 'PreconditioningEnabled' AND e.source = 'telemetry'
      AND e.kind IN ('climate', 'climate_end')
    """)
  end

  def down do
    alter table(:fleet_events, prefix: "private") do
      remove :detail
    end
  end
end
