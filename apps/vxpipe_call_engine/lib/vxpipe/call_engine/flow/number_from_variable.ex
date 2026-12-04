defmodule Vxpipe.CallEngine.Flow.NumberFromVariable do
  @moduledoc false

  alias Vxpipe.CallEngine.FlowValidation

  @enforce_keys [:section, :variable]
  defstruct @enforce_keys

  @type t :: %__MODULE__{section: String.t(), variable: String.t()}

  def new(value, path) do
    code = :invalid_flow
    message = "The flow is invalid."

    with {:ok, input} <-
           FlowValidation.normalize_map(
             value,
             [:section, :variable],
             code,
             message,
             path
           ),
         {:ok, section_input} <- FlowValidation.fetch(input, :section, code, message, path),
         {:ok, section} <-
           FlowValidation.identifier(
             section_input,
             code,
             message,
             path ++ ["section"]
           ),
         {:ok, variable_input} <-
           FlowValidation.fetch(input, :variable, code, message, path),
         {:ok, variable} <-
           FlowValidation.identifier(
             variable_input,
             code,
             message,
             path ++ ["variable"]
           ) do
      {:ok, %__MODULE__{section: section, variable: variable}}
    end
  end
end
