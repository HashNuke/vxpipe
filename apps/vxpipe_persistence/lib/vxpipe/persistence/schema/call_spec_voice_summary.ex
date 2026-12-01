defmodule Vxpipe.Persistence.Schema.CallSpecVoiceSummary do
  use Ecto.Schema
  import Ecto.Changeset

  alias Vxpipe.Persistence.Schema.CallSpec

  @primary_key false
  schema "call_spec_voice_summaries" do
    belongs_to(:call_spec, CallSpec, primary_key: true)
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
      :call_spec_id,
      :field_key,
      :provider,
      :credential_name,
      :voice_id,
      :summary,
      :updated_at
    ])
    |> validate_required([
      :call_spec_id,
      :field_key,
      :provider,
      :credential_name,
      :voice_id,
      :summary,
      :updated_at
    ])
    |> foreign_key_constraint(:call_spec_id)
  end
end
