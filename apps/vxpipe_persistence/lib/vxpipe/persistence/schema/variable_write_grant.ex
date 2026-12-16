defmodule Vxpipe.Persistence.Schema.VariableWriteGrant do
  use Ecto.Schema

  @primary_key false
  schema "variable_write_grants" do
    belongs_to(:api_key, Vxpipe.Persistence.Schema.ApiKey, primary_key: true)
    belongs_to(:flow, Vxpipe.Persistence.Schema.Flow, primary_key: true)
    field(:fields, :map)
  end
end
