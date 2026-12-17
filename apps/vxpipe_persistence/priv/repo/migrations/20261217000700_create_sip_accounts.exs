defmodule Vxpipe.Persistence.Repo.Migrations.CreateSIPAccounts do
  use Ecto.Migration

  def change do
    create table(:sip_accounts) do
      add(:tenant_id, references(:tenants, on_delete: :delete_all), null: false)
      add(:public_id, :uuid, null: false)
      add(:version, :bigint, null: false)
      add(:name, :string, null: false)
      add(:server, :string, null: false)
      add(:port, :integer, null: false)
      add(:username, :string, null: false)
      add(:auth, :string)
      add(:extension, :string)
      add(:key_id, :string, null: false)
      add(:ciphertext, :binary, null: false)
      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:sip_accounts, [:public_id]))
    create(unique_index(:sip_accounts, [:tenant_id, :name]))
    # A registration on another tenant must never take over an existing PBX contact.
    create(unique_index(:sip_accounts, [:server, :port, :username]))
    create(constraint(:sip_accounts, :sip_account_port, check: "port BETWEEN 1 AND 65535"))
    create(constraint(:sip_accounts, :sip_account_version, check: "version > 0"))
  end
end
