defmodule Vxpipe.Persistence.Schema.DataRequest do
  @moduledoc false
  use Ecto.Schema
  @primary_key {:id, Ecto.UUID, autogenerate: false}
  @derive {Inspect, only: [:id, :requested_at, :expires_at]}
  schema "data_requests" do
    belongs_to(:call, Vxpipe.Persistence.Schema.Call)
    belongs_to(:destination, Vxpipe.Persistence.Schema.DataDestination, type: Ecto.UUID)
    field(:destination_revision, :integer)
    field(:participant_key, :string)
    field(:participant_id, :string)
    field(:activation_id, :string)
    field(:incarnation_id, :string)
    field(:requested_at, :utc_datetime_usec)
    field(:expires_at, :utc_datetime_usec)
    field(:token_digest, :binary, redact: true)
    field(:response_digest, :binary, redact: true)
    field(:failed_at, :utc_datetime_usec)
    field(:failure_reason, Ecto.Enum, values: [:participant_unavailable])
    field(:committed_at, :utc_datetime_usec)
    field(:queued_at, :utc_datetime_usec)
    field(:superseded_at, :utc_datetime_usec)
    field(:event_id, :string)
    field(:success, :boolean)
    field(:global_revision, :integer)
    field(:section_revisions, :map)
  end
end
