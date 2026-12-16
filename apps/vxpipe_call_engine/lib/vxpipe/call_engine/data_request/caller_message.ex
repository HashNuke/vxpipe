defmodule Vxpipe.CallEngine.DataRequest.CallerMessage do
  @moduledoc "Private per-submission identity and text, independent of client-supplied command IDs."
  @derive {Inspect, only: []}
  @enforce_keys [:id, :text]
  defstruct @enforce_keys
end
