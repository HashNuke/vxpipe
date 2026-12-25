defmodule Vxpipe.Persistence.Repo.Migrations.SignalInspectionChanges do
  use Ecto.Migration

  @history ~w(call_facts call_variable_snapshots call_artifacts)

  def up do
    # A statement can insert a batch of facts. Resolve each call only once.
    execute("""
    CREATE FUNCTION vxpipe_inspection_changed() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      PERFORM pg_notify('vxc_' || t.key || '_' || c.public_id::text, '')
      FROM (SELECT DISTINCT call_id FROM changed_rows) r
      JOIN calls c ON c.id = r.call_id JOIN tenants t ON t.id = c.tenant_id;
      RETURN NULL;
    END
    $$
    """)

    for table <- @history do
      execute("""
      CREATE TRIGGER signal_inspection_change AFTER INSERT ON #{table}
      REFERENCING NEW TABLE AS changed_rows
      FOR EACH STATEMENT EXECUTE FUNCTION vxpipe_inspection_changed()
      """)
    end

    execute("""
    CREATE FUNCTION vxpipe_call_changed() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      PERFORM pg_notify('vxc_' || t.key || '_' || NEW.public_id::text, '')
      FROM tenants t WHERE t.id = NEW.tenant_id;
      RETURN NULL;
    END
    $$
    """)

    execute("""
    CREATE TRIGGER signal_call_change AFTER UPDATE ON calls
    FOR EACH ROW WHEN (OLD IS DISTINCT FROM NEW)
    EXECUTE FUNCTION vxpipe_call_changed()
    """)
  end

  def down do
    execute("DROP TRIGGER signal_call_change ON calls")
    execute("DROP FUNCTION vxpipe_call_changed()")

    for table <- @history do
      execute("DROP TRIGGER signal_inspection_change ON #{table}")
    end

    execute("DROP FUNCTION vxpipe_inspection_changed()")
  end
end
