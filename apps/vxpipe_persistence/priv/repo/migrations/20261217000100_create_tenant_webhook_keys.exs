defmodule Vxpipe.Persistence.Repo.Migrations.CreateTenantWebhookKeys do
  use Ecto.Migration

  alias Vxpipe.Persistence.TenantWebhookKeys

  def up do
    create table(:tenant_webhook_keys, primary_key: false) do
      add(:tenant_id, references(:tenants, on_delete: :delete_all), primary_key: true)
      add(:version, :bigint, null: false)
      add(:public_keys, {:array, :text}, null: false)
      add(:key_id, :string, null: false)
      add(:ciphertext, :binary, null: false)
      timestamps(type: :utc_datetime_usec)
    end

    create(
      constraint(:tenant_webhook_keys, :valid_webhook_keys,
        check: "version > 0 AND cardinality(public_keys) BETWEEN 1 AND 2"
      )
    )

    flush()
    :ok = TenantWebhookKeys.backfill(TenantWebhookKeys.configured(repo()))
  end

  def down do
    drop(table(:tenant_webhook_keys))
  end
end
