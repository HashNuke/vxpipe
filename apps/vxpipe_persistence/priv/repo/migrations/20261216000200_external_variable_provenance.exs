defmodule Vxpipe.Persistence.Repo.Migrations.ExternalVariableProvenance do
  use Ecto.Migration

  def up do
    drop(constraint(:call_variable_snapshots, :call_variable_snapshots_provenance))

    alter table(:call_variable_snapshots) do
      add(:request_id, :uuid)
      add(:success, :boolean)
      add(:changed_paths_by_section, :map)
    end

    create(
      constraint(:call_variable_snapshots, :call_variable_snapshots_provenance,
        check: """
        ((kind = 'update' AND source IS NOT NULL AND source IN ('model','dtmf') AND event_id IS NOT NULL
           OR kind = 'baseline' AND source IS NULL AND event_id IS NULL)
           AND request_id IS NULL AND success IS NULL AND changed_paths_by_section IS NULL)
        OR (kind = 'update' AND source IS NOT NULL AND event_id IS NOT NULL
          AND participant_id IS NULL AND activation_id IS NULL AND source_participant_id IS NULL
          AND section IS NULL AND section_revision IS NULL AND changed_paths IS NULL
          AND changed_paths_by_section IS NOT NULL AND jsonb_typeof(changed_paths_by_section) = 'object'
          AND ((source = 'data_request' AND request_id IS NOT NULL)
            OR (source = 'api' AND request_id IS NULL AND success IS NULL)))
        """
      )
    )
  end

  def down do
    drop(constraint(:call_variable_snapshots, :call_variable_snapshots_provenance))

    create(
      constraint(:call_variable_snapshots, :call_variable_snapshots_provenance,
        check: """
        (kind = 'update' AND source IS NOT NULL AND source IN ('model','dtmf') AND event_id IS NOT NULL)
        OR (kind = 'baseline' AND source IS NULL AND event_id IS NULL)
        """
      )
    )

    alter table(:call_variable_snapshots) do
      remove(:request_id)
      remove(:success)
      remove(:changed_paths_by_section)
    end
  end
end
