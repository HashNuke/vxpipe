defmodule Vxpipe.Persistence.Repo.Migrations.CreateProviderCatalogs do
  use Ecto.Migration

  def change do
    create table(:provider_catalogs, primary_key: false) do
      add(:key, :text, primary_key: true)
      add(:format, :smallint, null: false)
      add(:credential_id, references(:provider_credentials, on_delete: :delete_all))
      add(:credential_version, :integer)
      add(:digest, :binary, null: false)
      add(:value, :binary, null: false)
      add(:checked_at, :timestamptz, null: false)
    end

    execute("ALTER TABLE provider_catalogs ALTER COLUMN value SET COMPRESSION lz4", "")
    create(index(:provider_catalogs, [:credential_id], where: "credential_id IS NOT NULL"))
  end
end
