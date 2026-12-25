defmodule Vxpipe.Persistence.Repo.Migrations.CreateInstallationKeys do
  use Ecto.Migration

  @stores [
    {:provider_credentials, :encryption_key_id, :encrypted_payload},
    {:tenant_mcp_connections, :encryption_key_id, :encrypted_payload},
    {:tenant_mcp_oauth_attempts, :encryption_key_id, :encrypted_payload},
    {:tenant_webhook_keys, :key_id, :ciphertext},
    {:telephony_services, :sip_key_id, :sip_ciphertext},
    {:sip_accounts, :key_id, :ciphertext},
    {:data_destinations, :key_id, :ciphertext}
  ]

  def up do
    execute("""
    CREATE TABLE installation_keys (
      singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
      installation uuid NOT NULL DEFAULT gen_random_uuid(),
      fresh boolean NOT NULL,
      revision bigint NOT NULL DEFAULT 0,
      active_id text,
      envelope bytea,
      CHECK ((revision = 0 AND active_id IS NULL AND envelope IS NULL)
          OR (revision > 0 AND active_id IS NOT NULL AND envelope IS NOT NULL))
    )
    """)

    empty_stores =
      Enum.map_join(@stores, " AND ", fn {table, key, _} ->
        "NOT EXISTS (SELECT 1 FROM #{table} WHERE #{key} IS NOT NULL)"
      end)

    execute("""
    INSERT INTO installation_keys (fresh)
    SELECT EXISTS (SELECT 1 FROM authentication_installations
      WHERE key = 'default' AND bootstrap_mode = 'first_run' AND setup_completed_at IS NULL)
      AND NOT EXISTS (SELECT 1 FROM users)
      AND NOT EXISTS (SELECT 1 FROM tenants)
      AND NOT EXISTS (SELECT 1 FROM installation_setups)
      AND #{empty_stores}
    """)

    execute("""
    CREATE FUNCTION preserve_installation_keys() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      IF TG_OP = 'DELETE' AND OLD.revision = 0 THEN RETURN OLD; END IF;
      IF TG_OP = 'DELETE' OR NEW.installation <> OLD.installation OR NEW.fresh <> OLD.fresh
         OR NEW.revision <> OLD.revision + 1 THEN
        RAISE EXCEPTION 'invalid installation key transition' USING ERRCODE = '23514';
      END IF;
      RETURN NEW;
    END
    $$
    """)

    execute("""
    CREATE TRIGGER preserve_installation_keys BEFORE UPDATE OR DELETE ON installation_keys
    FOR EACH ROW EXECUTE FUNCTION preserve_installation_keys()
    """)

    # Every encrypted mutation shares this lock through commit. Rotation and
    # retirement take the conflicting FOR UPDATE lock before inspecting stores.
    execute("""
    CREATE FUNCTION guard_installation_key() RETURNS trigger LANGUAGE plpgsql AS $$
    DECLARE
      writer text;
      incoming text;
    BEGIN
      SELECT active_id INTO STRICT writer FROM installation_keys WHERE singleton FOR SHARE;
      incoming := to_jsonb(NEW) ->> TG_ARGV[0];
      IF writer IS NOT NULL AND incoming IS NOT NULL AND incoming <> writer THEN
        RAISE EXCEPTION 'inactive credential key' USING ERRCODE = '23514';
      END IF;
      RETURN NEW;
    END
    $$
    """)

    for {table, key, payload} <- @stores do
      execute("""
      CREATE TRIGGER guard_installation_key
      BEFORE INSERT OR UPDATE OF #{key}, #{payload} ON #{table}
      FOR EACH ROW EXECUTE FUNCTION guard_installation_key('#{key}')
      """)
    end
  end

  def down do
    execute("LOCK TABLE installation_keys IN ACCESS EXCLUSIVE MODE")

    execute("""
    DO $$ BEGIN
      IF NOT EXISTS (SELECT 1 FROM installation_keys WHERE revision = 0) THEN
        RAISE EXCEPTION 'refusing to remove an initialized keyring';
      END IF;
    END $$
    """)

    for {table, _, _} <- @stores do
      execute("DROP TRIGGER guard_installation_key ON #{table}")
    end

    execute("DROP FUNCTION guard_installation_key()")
    drop(table(:installation_keys))
    execute("DROP FUNCTION preserve_installation_keys()")
  end
end
