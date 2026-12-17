defmodule Vxpipe.Persistence.Repo.Migrations.TrackSIPCredentialRevision do
  use Ecto.Migration

  def change do
    alter table(:sip_accounts) do
      add(:credential_revision, :bigint, null: false, default: 1)
    end

    create(constraint(:sip_accounts, :sip_credential_revision, check: "credential_revision > 0"))
  end
end
