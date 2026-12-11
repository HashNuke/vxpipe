defmodule Vxpipe.CallEngine.EntryHandoff do
  @moduledoc "An automatic transfer from the current Entry activation to the call handler."

  @enforce_keys [:activation_id, :reason]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          activation_id: String.t(),
          reason: :opening_completed | :key_wait_elapsed
        }
end
