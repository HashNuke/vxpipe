defmodule Vxpipe.Persistence.Repo.Migrations.TimestampInstallationKeys do
  use Ecto.Migration

  def up do
    alter table(:installation_keys) do
      add(:initialized_at, :timestamptz)
      add(:changed_at, :timestamptz)
    end

    # A keyring converted offline predates these columns. Its original
    # creation time is unknown. Don't manufacture a historical timestamp.
    execute("""
    CREATE FUNCTION timestamp_installation_keys() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      NEW.changed_at := clock_timestamp();
      NEW.initialized_at := CASE WHEN OLD.revision = 0 THEN NEW.changed_at ELSE OLD.initialized_at END;
      RETURN NEW;
    END
    $$
    """)

    execute("""
    CREATE TRIGGER timestamp_installation_keys BEFORE UPDATE ON installation_keys
    FOR EACH ROW EXECUTE FUNCTION timestamp_installation_keys()
    """)
  end

  def down do
    execute("DROP TRIGGER timestamp_installation_keys ON installation_keys")
    execute("DROP FUNCTION timestamp_installation_keys()")

    alter table(:installation_keys) do
      remove(:changed_at)
      remove(:initialized_at)
    end
  end
end
