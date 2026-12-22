defmodule TeslaMate.Repo.Migrations.AddMotionSubscriptionRequest do
  use Ecto.Migration

  def change do
    alter table(:user_cars, prefix: "private") do
      add :motion_requested_at, :utc_datetime_usec
    end
  end
end
