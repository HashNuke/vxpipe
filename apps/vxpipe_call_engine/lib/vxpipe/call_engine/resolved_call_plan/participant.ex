defmodule Vxpipe.CallEngine.ResolvedCallPlan.Participant do
  @moduledoc false

  @derive {Inspect, except: [:outbound_from]}

  alias Vxpipe.CallEngine.Flow.ConnectionIntent
  alias Vxpipe.CallEngine.Flow.Guardrails
  alias Vxpipe.CallEngine.Flow.TransferHistory
  alias Vxpipe.CallEngine.Flow.VariablePermissions
  alias Vxpipe.CallEngine.ResolvedCallPlan.{Capabilities, MediaPolicy, OpeningAudio, ToolBinding}

  @enforce_keys [
    :flow_key,
    :participant_id,
    :activation_id,
    :kind,
    :description,
    :connection,
    :transfer_notice,
    :prompt,
    :first_message,
    :first_message_text,
    :capabilities,
    :while_present,
    :tools,
    :transfers,
    :transfer_history,
    :variable_permissions
  ]
  defstruct @enforce_keys ++
              [
                briefing_template: nil,
                outbound_from: nil,
                keypad_actions: [],
                wait_for_key_ms: nil,
                on_no_key: nil,
                name: nil,
                model_type: nil,
                opening: nil,
                opening_voice_path: nil,
                telephony_service: nil,
                guardrails: %Guardrails{}
              ]

  @type t :: %__MODULE__{
          flow_key: String.t(),
          participant_id: String.t(),
          activation_id: nil | String.t(),
          kind: :human | :agent | :entry,
          wait_for_key_ms: nil | 1000..30000,
          on_no_key: nil | :handoff | :hangup,
          name: nil | String.t(),
          model_type: nil | :llm | :speech_to_speech,
          description: nil | String.t(),
          connection: nil | ConnectionIntent.t(),
          telephony_service: nil | Vxpipe.CallEngine.Telephony.ServiceReference.t(),
          transfer_notice: nil | String.t(),
          prompt: nil | String.t(),
          first_message: nil | atom(),
          first_message_text: nil | String.t(),
          capabilities: Capabilities.t(),
          opening: nil | OpeningAudio.t(),
          opening_voice_path: nil | [String.t()],
          while_present: MediaPolicy.t(),
          tools: %{optional(String.t()) => ToolBinding.t()},
          briefing_template: nil | Solid.Template.t(),
          outbound_from: nil | String.t(),
          keypad_actions: [Vxpipe.CallEngine.Flow.KeypadAction.t()],
          transfers: [String.t()],
          transfer_history: nil | TransferHistory.t(),
          variable_permissions: VariablePermissions.t(),
          guardrails: Guardrails.t()
        }
end
