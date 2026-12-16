defmodule Vxpipe.Persistence.Repo.Migrations.CreateDataRequests do
  use Ecto.Migration

  def change do
    create table(:data_requests, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:call_id, references(:calls, on_delete: :delete_all), null: false)

      add(:destination_id, references(:data_destinations, type: :uuid, on_delete: :delete_all),
        null: false
      )

      add(:destination_revision, :integer, null: false)
      add(:participant_key, :string, null: false)
      add(:participant_id, :string, null: false)
      add(:activation_id, :string, null: false)
      add(:incarnation_id, :string, null: false)
      add(:requested_at, :utc_datetime_usec, null: false)
      add(:expires_at, :utc_datetime_usec, null: false)
      add(:response_digest, :binary)
      add(:failed_at, :utc_datetime_usec)
      add(:failure_reason, :string)
      add(:committed_at, :utc_datetime_usec)
      add(:queued_at, :utc_datetime_usec)
      add(:superseded_at, :utc_datetime_usec)
      add(:event_id, :string)
      add(:success, :boolean)
      add(:global_revision, :bigint)
      add(:section_revisions, :map)
    end

    create(index(:data_requests, [:call_id, :participant_key]))
    create(index(:data_requests, [:destination_id]))

    create(
      constraint(:data_requests, :data_request_lifetime,
        check: """
          expires_at > requested_at AND destination_revision > 0 AND
          participant_key <> '' AND participant_id <> '' AND activation_id <> '' AND incarnation_id <> ''
        """
      )
    )

    create(
      constraint(:data_requests, :data_request_receipt,
        check: """
          num_nonnulls(queued_at, superseded_at) <= 1 AND
          (response_digest IS NULL OR octet_length(response_digest) = 32) AND (
            (committed_at IS NULL AND
              num_nonnulls(queued_at, superseded_at, event_id, success, global_revision, section_revisions) = 0 AND
              ((response_digest IS NULL AND failed_at IS NULL AND failure_reason IS NULL) OR
               (response_digest IS NOT NULL AND failed_at IS NOT NULL AND failure_reason IS NOT NULL AND
                failure_reason = 'participant_unavailable'))) OR
            (committed_at IS NOT NULL AND failed_at IS NULL AND failure_reason IS NULL AND
              num_nonnulls(response_digest, event_id, success, global_revision, section_revisions) = 5)
          )
        """
      )
    )
  end
end
