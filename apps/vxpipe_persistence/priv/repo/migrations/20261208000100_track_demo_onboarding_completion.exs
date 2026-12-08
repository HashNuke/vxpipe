defmodule Vxpipe.Persistence.Repo.Migrations.TrackDemoOnboardingCompletion do
  use Ecto.Migration

  def change do
    alter table(:installation_setups) do
      add(:onboarding_complete, :boolean, null: false, default: false)
    end
  end
end
