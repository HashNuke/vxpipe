defmodule Vxpipe.CallEngine.ResolvedCallPlan.OpeningAudio do
  @moduledoc false

  @derive {Inspect, only: [:type]}
  @enforce_keys [:type, :text, :url]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          type: :text | :file_url,
          text: String.t() | nil,
          url: String.t() | nil
        }
end
