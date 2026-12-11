defmodule Vxpipe.Persistence.Repo.Migrations.AddVariableUpdateProvenance do
  use Ecto.Migration

  def up do
    rename(table(:call_variable_snapshots), :tool_call_id, to: :event_id)

    alter table(:call_variable_snapshots) do
      modify(:event_id, :string, size: 256)
      add(:source, :string)
    end

    execute("""
    UPDATE call_variable_snapshots
    SET source = 'model'
    WHERE kind = 'update' AND event_id IS NOT NULL
    """)

    create(
      constraint(:call_variable_snapshots, :call_variable_snapshots_provenance,
        check: """
        (kind = 'update' AND source IS NOT NULL AND source IN ('model', 'dtmf') AND event_id IS NOT NULL)
        OR (kind = 'baseline' AND source IS NULL AND event_id IS NULL)
        """
      )
    )
  end

  def down do
    drop(constraint(:call_variable_snapshots, :call_variable_snapshots_provenance))

    alter table(:call_variable_snapshots) do
      remove(:source)
      modify(:event_id, :string, size: 255)
    end

    rename(table(:call_variable_snapshots), :event_id, to: :tool_call_id)
  end
end
