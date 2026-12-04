defmodule Vxpipe.CallEngine.Flow.VariableSection do
  @moduledoc false

  alias Vxpipe.CallEngine.Flow.VariableSchema
  alias Vxpipe.CallEngine.FlowValidation

  @derive {Inspect, except: [:validator]}
  @enforce_keys [:name, :schema, :validator]
  defstruct @enforce_keys

  @type t :: %__MODULE__{name: String.t(), schema: map(), validator: JSV.Root.t()}

  def new(name, value, path) do
    code = :invalid_flow
    message = "The flow is invalid."

    with {:ok, name} <- FlowValidation.identifier(name, code, message, path),
         {:ok, input} <-
           FlowValidation.normalize_map(value, [:schema], code, message, path),
         {:ok, schema} <- FlowValidation.fetch(input, :schema, code, message, path),
         {:ok, validator} <- VariableSchema.compile(schema, path ++ ["schema"]) do
      {:ok, %__MODULE__{name: name, schema: schema, validator: validator}}
    end
  end
end
