defmodule Vxpipe.Persistence.Repo.Migrations.CreateDataDestinations do
  use Ecto.Migration

  def change do
    create table(:data_destinations, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:tenant_id, references(:tenants, on_delete: :delete_all), null: false)
      add(:url, :text, null: false)
      add(:revision, :integer, null: false)
      add(:fields, :map, null: false)
      add(:callback_digest, :binary)
      add(:key_id, :string)
      add(:ciphertext, :binary)
      add(:disabled_at, :utc_datetime_usec)
      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:data_destinations, [:tenant_id, :url], where: "disabled_at IS NULL"))
    create(unique_index(:data_destinations, [:callback_digest]))

    create(
      constraint(:data_destinations, :active_destination_keys,
        check: """
        (disabled_at IS NULL AND callback_digest IS NOT NULL AND ciphertext IS NOT NULL AND key_id IS NOT NULL)
        OR (disabled_at IS NOT NULL AND callback_digest IS NULL AND ciphertext IS NULL AND key_id IS NULL)
        """
      )
    )
  end
end
