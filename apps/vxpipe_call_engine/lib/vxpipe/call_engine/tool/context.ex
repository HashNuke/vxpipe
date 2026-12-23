defmodule Vxpipe.CallEngine.Tool.Context do
  @moduledoc false

  @enforce_keys [
    :tenant_id,
    :room_id,
    :incarnation_id,
    :agent_participant_id,
    :source_participant_id,
    :connection_id,
    :command_id,
    :correlation_id
  ]
  defstruct @enforce_keys ++
              [
                :activation_id,
                :attachment,
                :agent_request_id,
                :deadline_ms,
                :tool_call_id,
                :native_turn,
                :native_call,
                :source_capability,
                :request_origin,
                :source_policy_revision,
                :agent_policy_revision,
                structured_caller_input?: false,
                audio_response: false,
                tenant_timezone: "UTC"
              ]

  @type t :: %__MODULE__{
          tenant_id: String.t(),
          room_id: String.t(),
          incarnation_id: String.t(),
          agent_participant_id: String.t(),
          source_participant_id: String.t(),
          connection_id: String.t(),
          command_id: String.t(),
          correlation_id: String.t(),
          activation_id: String.t() | nil,
          attachment: reference() | nil,
          agent_request_id: nil | String.t(),
          deadline_ms: integer() | nil,
          tool_call_id: nil | String.t(),
          native_turn: nil | atom() | String.t(),
          native_call: nil | reference(),
          source_capability: nil | pid(),
          request_origin: nil | :caller | :engine | :sts,
          source_policy_revision: non_neg_integer() | nil,
          agent_policy_revision: non_neg_integer() | nil,
          structured_caller_input?: boolean(),
          audio_response: boolean(),
          tenant_timezone: String.t()
        }
end
