defmodule Vxpipe.Persistence.Repo.Migrations.AddMorseProviderOptIn do
  use Ecto.Migration

  def change do
    alter table(:installation_diagnostics_settings) do
      add(:morse_provider_enabled, :boolean, null: false, default: false)
    end
  end
end
