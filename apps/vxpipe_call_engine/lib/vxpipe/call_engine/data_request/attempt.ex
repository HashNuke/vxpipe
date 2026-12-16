defmodule Vxpipe.CallEngine.DataRequest.Attempt do
  @moduledoc "Private attempt identity. Only the outbound worker receives a frozen variable view."
  @derive {Inspect, only: [:id, :deadline]}
  @enforce_keys [
    :id,
    :tenant_id,
    :call_id,
    :room_id,
    :incarnation_id,
    :caller_id,
    :connection,
    :participant_key,
    :retry?,
    :participant_id,
    :requested_at,
    :activation_id,
    :binding,
    :deadline,
    :expires_at,
    :revisions,
    :variables
  ]
  defstruct @enforce_keys ++ [caller_messages: nil]
end
