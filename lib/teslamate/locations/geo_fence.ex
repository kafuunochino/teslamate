defmodule TeslaMate.Locations.GeoFence do
  use Ecto.Schema

  import Ecto.Changeset

  schema "geofences" do
    field :user_id, :id
    field :name, :string
    field :latitude, :decimal, read_after_writes: true
    field :longitude, :decimal, read_after_writes: true
    field :radius, :integer

    field :billing_type, Ecto.Enum, values: [:per_kwh, :per_minute], read_after_writes: true
    field :cost_per_unit, :decimal, read_after_writes: true
    field :session_fee, :decimal, read_after_writes: true

    timestamps()
  end

  @doc false
  def changeset(geofence, attrs) do
    geofence
    |> cast(attrs, [
      :name,
      :radius,
      :latitude,
      :longitude,
      :cost_per_unit,
      :session_fee,
      :billing_type
    ])
    |> validate_required([:name, :latitude, :longitude, :radius])
    |> validate_length(:name, max: 255)
    |> validate_number(:latitude, greater_than_or_equal_to: -90, less_than_or_equal_to: 90)
    |> validate_number(:longitude, greater_than_or_equal_to: -180, less_than_or_equal_to: 180)
    |> validate_number(:cost_per_unit,
      greater_than_or_equal_to: Decimal.new("-99999.9999"),
      less_than_or_equal_to: Decimal.new("99999.9999")
    )
    |> validate_number(:radius, greater_than: 0, less_than: 5000)
    |> validate_number(:session_fee,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: Decimal.new("999999999999.99")
    )
    |> update_change(:name, &String.trim/1)
  end
end
