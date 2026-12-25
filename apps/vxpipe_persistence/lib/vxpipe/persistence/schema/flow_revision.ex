defmodule Vxpipe.Persistence.Schema.FlowRevision do
  use Ecto.Schema
  import Ecto.Changeset

  alias Vxpipe.Persistence.Schema.{Flow, ParticipantRoute, TelephonyRoute}

  schema "flow_revisions" do
    field(:revision, :integer)
    field(:schema_version, :string)
    field(:flow_definition, :map, source: :source)
    field(:source_digest, :string)
    field(:compiled_metadata, :map)
    field(:validation_errors, {:array, :map})
    field(:validation_warnings, {:array, :map})

    belongs_to(:flow, Flow)
    has_many(:participant_routes, ParticipantRoute)
    has_many(:telephony_routes, TelephonyRoute)

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def changeset(revision, attributes) do
    revision
    |> cast(attributes, [
      :revision,
      :schema_version,
      :flow_definition,
      :source_digest,
      :compiled_metadata,
      :validation_errors,
      :validation_warnings,
      :flow_id
    ])
    |> validate_required([
      :revision,
      :schema_version,
      :flow_definition,
      :source_digest,
      :compiled_metadata,
      :validation_errors,
      :flow_id
    ])
    |> validate_number(:revision, greater_than: 0)
    |> validate_length(:schema_version, is: 11)
    |> validate_length(:source_digest, is: 64)
    |> foreign_key_constraint(:flow_id)
    |> unique_constraint(:revision,
      name: :flow_revisions_flow_id_revision_index
    )
  end
end
