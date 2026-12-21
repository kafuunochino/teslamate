defmodule TeslaMate.Settings.CarSettings do
  use Ecto.Schema
  import Ecto.Changeset

  alias TeslaMate.Log.Car

  schema "car_settings" do
    field :suspend_min, :integer, default: 21
    field :suspend_after_idle_min, :integer, default: 15
    field :req_not_unlocked, :boolean, default: false
    field :free_supercharging, :boolean, default: false
    field :use_streaming_api, :boolean, default: true
    field :enabled, :boolean, default: true
    field :polling_interval, :integer, default: 0
    field :wake_confirm_seconds, :integer
    field :lfp_battery, :boolean, default: false

    has_one :car, Car, foreign_key: :settings_id
  end

  @required_fields [
    :suspend_min,
    :suspend_after_idle_min,
    :req_not_unlocked,
    :free_supercharging,
    :use_streaming_api,
    :enabled,
    :polling_interval,
    :lfp_battery
  ]

  def passive_default?, do: Application.get_env(:teslamate, :passive_default, false)
  def defaults, do: %__MODULE__{enabled: not passive_default?()}

  def polling_intervals, do: [0, 5, 10, 15, 30, 60, 120, 300]

  # Suspend time is converted to milliseconds for the state machine timer.
  @max_timer_minutes div(4_294_967_295, 60_000)

  @doc false
  def changeset(units, attrs) do
    units
    |> cast(attrs, [:wake_confirm_seconds | @required_fields])
    |> validate_required(@required_fields)
    |> validate_number(:wake_confirm_seconds,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 600
    )
    |> check_constraint(:wake_confirm_seconds, name: :car_settings_wake_confirm_seconds_valid)
    |> validate_inclusion(:polling_interval, polling_intervals())
    |> validate_number(:suspend_min, greater_than: 0, less_than_or_equal_to: @max_timer_minutes)
    |> validate_number(:suspend_after_idle_min,
      greater_than: 0,
      less_than_or_equal_to: @max_timer_minutes
    )
    |> check_constraint(:polling_interval, name: :car_settings_polling_interval_valid)
  end
end
