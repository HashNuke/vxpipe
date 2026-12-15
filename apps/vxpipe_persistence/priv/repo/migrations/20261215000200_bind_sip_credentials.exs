defmodule Vxpipe.Persistence.Repo.Migrations.BindSipCredentials do
  use Ecto.Migration

  def up do
    alter table(:telephony_services) do
      add(:sip_credential_id, :uuid)
      add(:sip_key_id, :string)
      add(:sip_ciphertext, :binary)
    end

    create(unique_index(:telephony_services, [:sip_credential_id]))

    create(
      constraint(:telephony_services, :tenant_sip_credential,
        check: """
        (sip_credential_id IS NULL AND sip_key_id IS NULL AND sip_ciphertext IS NULL)
        OR (sip_credential_id IS NOT NULL AND connection_type IS NOT DISTINCT FROM 'sip'
          AND provider = 'telnyx' AND credential_id IS NOT NULL AND credential_name IS NULL
          AND provider_connection_id IS NOT NULL AND (sip_key_id IS NULL) = (sip_ciphertext IS NULL))
        """
      )
    )
  end

  def down do
    execute("""
    DO $$ BEGIN
      IF EXISTS (SELECT 1 FROM telephony_services WHERE sip_credential_id IS NOT NULL) THEN
        RAISE EXCEPTION 'Remove SIP bindings before reverting SIP credentials';
      END IF;
    END $$;
    """)

    drop(constraint(:telephony_services, :tenant_sip_credential))
    drop(unique_index(:telephony_services, [:sip_credential_id]))

    alter table(:telephony_services) do
      remove(:sip_credential_id)
      remove(:sip_key_id)
      remove(:sip_ciphertext)
    end
  end
end
