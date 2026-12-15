defmodule Vxpipe.Persistence.Repo.Migrations.AddSipConnectionType do
  use Ecto.Migration

  def up do
    alter table(:telephony_services) do
      add(:connection_type, :string)
    end

    create(
      constraint(:telephony_services, :telephony_services_connection_type,
        check:
          "connection_type IS NULL OR (connection_type = 'sip' AND provider = 'telnyx' AND credential_id IS NOT NULL AND answering_machine_detection = 'disabled')"
      )
    )
  end

  def down do
    execute("""
    DO $$ BEGIN
      IF EXISTS (SELECT 1 FROM telephony_services WHERE connection_type IS NOT NULL) THEN
        RAISE EXCEPTION 'Remove SIP bindings before reverting connection types';
      END IF;
    END $$;
    """)

    alter table(:telephony_services) do
      remove(:connection_type)
    end
  end
end
