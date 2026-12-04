defmodule Vxpipe.Persistence.Schema.FlowVoiceSummary do
  use Ecto.Schema
  import Ecto.Changeset

  alias Vxpipe.Persistence.Schema.Flow

  @primary_key false
  schema "flow_voice_summaries" do
    belongs_to(:flow, Flow, primary_key: true)
    field(:field_key, :string, primary_key: true)
    field(:provider, :string)
    field(:credential_name, :string)
    field(:voice_id, :string)
    field(:summary, :string)
    field(:updated_at, :utc_datetime_usec)
  end

  def changeset(summary, attributes) do
    summary
    |> cast(attributes, [
      :flow_id,
      :field_key,
      :provider,
      :credential_name,
      :voice_id,
      :summary,
      :updated_at
    ])
    |> validate_required([
      :flow_id,
      :field_key,
      :provider,
      :credential_name,
      :voice_id,
      :summary,
      :updated_at
    ])
    |> foreign_key_constraint(:flow_id)
  end
end
