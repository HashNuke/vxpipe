defmodule Vxpipe.Persistence.Schema.FlowPublication do
  use Ecto.Schema

  schema "flow_publications" do
    field(:version, :integer)
    field(:published_at, :utc_datetime_usec)
    belongs_to(:flow, Vxpipe.Persistence.Schema.Flow)
    belongs_to(:flow_revision, Vxpipe.Persistence.Schema.FlowRevision)
  end
end
