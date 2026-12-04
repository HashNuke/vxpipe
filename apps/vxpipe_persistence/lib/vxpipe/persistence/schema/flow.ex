defmodule Vxpipe.Persistence.Schema.Flow do
  use Ecto.Schema
  import Ecto.Changeset

  alias Vxpipe.Persistence.Schema.{FlowRevision, Tenant}

  schema "flows" do
    field(:published_at, :utc_datetime_usec)
    field(:published_version, :integer)

    belongs_to(:tenant, Tenant)
    belongs_to(:published_revision, FlowRevision)

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(flow, attributes) do
    flow
    |> cast(attributes, [:tenant_id, :published_revision_id, :published_at, :published_version])
    |> validate_required([:tenant_id])
    |> foreign_key_constraint(:tenant_id)
    |> foreign_key_constraint(:published_revision_id)
  end
end
