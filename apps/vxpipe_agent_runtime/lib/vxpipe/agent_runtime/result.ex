defmodule Vxpipe.AgentRuntime.Result do
  @moduledoc "The bounded terminal result of one admitted runtime request."

  @derive {Inspect, only: [:status, :correlation, :reason]}
  @enforce_keys [:status, :correlation]
  defstruct @enforce_keys ++ [:dialogue, :reason]

  @type status :: :completed | :failed | :cancelled
  @type t :: %__MODULE__{
          status: status(),
          correlation: map(),
          dialogue: Vxpipe.AgentRuntime.Dialogue.t() | nil,
          reason: atom() | nil
        }

  @spec completed(Vxpipe.AgentRuntime.Dialogue.t(), map()) :: t()
  def completed(%Vxpipe.AgentRuntime.Dialogue{} = dialogue, correlation)
      when is_map(correlation) do
    %__MODULE__{status: :completed, dialogue: dialogue, correlation: correlation}
  end

  @spec failed(atom(), map()) :: t()
  def failed(reason, correlation) when is_atom(reason) and is_map(correlation) do
    %__MODULE__{status: :failed, reason: reason, correlation: correlation}
  end

  @spec cancelled(map()) :: t()
  def cancelled(correlation) when is_map(correlation) do
    %__MODULE__{status: :cancelled, correlation: correlation}
  end
end
