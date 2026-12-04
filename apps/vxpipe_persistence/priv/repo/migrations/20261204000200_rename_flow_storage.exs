defmodule Vxpipe.Persistence.Repo.Migrations.RenameFlowStorage do
  use Ecto.Migration

  @tables ~w(call_specs call_spec_revisions call_spec_publications call_spec_voice_summaries)
  @columns [
    call_spec_revisions: :call_spec_id,
    call_spec_publications: :call_spec_id,
    call_spec_publications: :call_spec_revision_id,
    call_spec_voice_summaries: :call_spec_id,
    calls: :call_spec_revision_id,
    participant_routes: :call_spec_revision_id,
    telephony_routes: :call_spec_revision_id
  ]

  def up, do: migrate(:up, "call_spec", "flow")
  def down, do: migrate(:down, "flow", "call_spec")

  defp migrate(direction, old, new) do
    for table <- @tables do
      current = current_name(table, direction)
      execute("ALTER TABLE #{current} RENAME TO #{String.replace(current, old, new)}")
    end

    for {table, column} <- @columns do
      target = current_name(to_string(table), opposite(direction))
      current = current_name(to_string(column), direction)

      execute(
        "ALTER TABLE #{target} RENAME COLUMN #{current} TO #{String.replace(current, old, new)}"
      )
    end

    # PostgreSQL keeps constraint, index and sequence names after a table rename.
    # Include named NOT NULL constraints on versions that create them.
    tables =
      Enum.map_join(
        @tables ++ ~w(calls participant_routes telephony_routes),
        ", ",
        &"'#{current_name(&1, opposite(direction))}'"
      )

    execute("""
    DO $$
    DECLARE obj record;
    BEGIN
      FOR obj IN SELECT t.relname, c.conname FROM pg_constraint c
        JOIN pg_class t ON t.oid = c.conrelid
        WHERE t.relnamespace = current_schema()::regnamespace AND t.relname IN (#{tables})
          AND strpos(c.conname, '#{old}') > 0
      LOOP
        EXECUTE format('ALTER TABLE %I RENAME CONSTRAINT %I TO %I', obj.relname,
                       obj.conname, replace(obj.conname, '#{old}', '#{new}'));
      END LOOP;
      FOR obj IN SELECT i.relname FROM pg_index x JOIN pg_class i ON i.oid = x.indexrelid
        JOIN pg_class t ON t.oid = x.indrelid
        WHERE t.relnamespace = current_schema()::regnamespace AND t.relname IN (#{tables})
          AND strpos(i.relname, '#{old}') > 0
      LOOP
        EXECUTE format('ALTER INDEX %I RENAME TO %I', obj.relname, replace(obj.relname, '#{old}', '#{new}'));
      END LOOP;
    END $$
    """)

    for name <- ~w(call_specs_id_seq call_spec_revisions_id_seq call_spec_publications_id_seq) do
      current = current_name(name, direction)
      execute("ALTER SEQUENCE #{current} RENAME TO #{String.replace(current, old, new)}")
    end

    revisions = current_name("call_spec_revisions", opposite(direction))
    old_label = String.replace(old, "_", " ")
    new_label = String.replace(new, "_", " ")

    execute("""
    UPDATE #{revisions} SET validation_errors = ARRAY(
      SELECT CASE WHEN err->>'code' = 'invalid_#{old}' THEN
        jsonb_set(err, '{code}', '"invalid_#{new}"') ||
          CASE WHEN err->>'message' = 'The #{old_label} is invalid.'
            THEN jsonb_build_object('message', 'The #{new_label} is invalid.') ELSE '{}'::jsonb END
        ELSE err END
      FROM unnest(validation_errors) WITH ORDINALITY AS errors(err, pos) ORDER BY pos)
    WHERE EXISTS (SELECT FROM unnest(validation_errors) err WHERE err->>'code' = 'invalid_#{old}')
    """)

    for endpoint <- ~w(source destination) do
      from = "#{endpoint}_#{old}_key"
      to = "#{endpoint}_#{new}_key"

      execute("""
      UPDATE call_facts SET payload = (payload - '#{from}') || jsonb_build_object('#{to}', payload->'#{from}')
      WHERE kind IN ('participant_transfer_started', 'participant_transfer_completed', 'participant_transfer_failed')
        AND payload ? '#{from}'
      """)
    end
  end

  defp current_name(name, :up), do: name
  defp current_name(name, :down), do: String.replace(name, "call_spec", "flow")
  defp opposite(:up), do: :down
  defp opposite(:down), do: :up
end
