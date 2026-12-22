defmodule Vxpipe.Calls.PreparedCall do
  @moduledoc "A durable call preparation with its immutable resolved runtime plan."

  alias Vxpipe.CallEngine.ResolvedCallPlan

  @derive {Inspect,
           except: [
             :initial_variables,
             :plan,
             :idempotency_key,
             :idempotency_digest,
             :to_number,
             :from_number,
             :incoming_from,
             :incoming_to,
             :caller_id_number,
             :caller_id_name,
             :caller_sip_uri
           ]}
  @enforce_keys [
    :id,
    :tenant_key,
    :flow_id,
    :flow_revision,
    :schema_version,
    :participant_routes,
    :entry_caller,
    :entry_receiver,
    :initial_variables,
    :plan,
    :plan_digest,
    :state,
    :room_id,
    :created_at,
    :started_at,
    :ended_at,
    :incarnation_id,
    :terminal_reason
  ]
  defstruct @enforce_keys ++
              [
                hangup_requested_at: nil,
                incarnation_binding_verified: false,
                gateway_cleanup_required: false,
                gateway_cleanup_completed_at: nil,
                outgoing_outcome: nil,
                dial_submitted_at: nil,
                answered_at: nil,
                dial_ended_at: nil,
                idempotency_key: nil,
                idempotency_digest: nil,
                to_number: nil,
                from_number: nil,
                incoming_from: nil,
                incoming_to: nil,
                caller_id_number: nil,
                caller_id_name: nil,
                caller_sip_uri: nil
              ]

  @type state :: :prepared | :admitting | :running | :ended | :failed
  @type outgoing_outcome ::
          :answered | :no_answer | :busy | :rejected | :failed | :machine | :unknown

  @type t :: %__MODULE__{
          id: String.t(),
          tenant_key: String.t(),
          flow_id: String.t(),
          flow_revision: pos_integer(),
          schema_version: String.t(),
          participant_routes: %{String.t() => String.t()},
          entry_caller: String.t(),
          entry_receiver: String.t(),
          initial_variables: map(),
          plan: ResolvedCallPlan.t(),
          plan_digest: binary(),
          hangup_requested_at: nil | DateTime.t(),
          incarnation_binding_verified: boolean(),
          gateway_cleanup_required: boolean(),
          gateway_cleanup_completed_at: nil | DateTime.t(),
          outgoing_outcome: nil | outgoing_outcome(),
          dial_submitted_at: nil | DateTime.t(),
          answered_at: nil | DateTime.t(),
          dial_ended_at: nil | DateTime.t(),
          idempotency_key: nil | String.t(),
          idempotency_digest: nil | binary(),
          to_number: nil | String.t(),
          from_number: nil | String.t(),
          incoming_from: nil | String.t(),
          incoming_to: nil | String.t(),
          caller_id_number: nil | String.t(),
          caller_id_name: nil | String.t(),
          caller_sip_uri: nil | String.t(),
          state: state(),
          room_id: String.t(),
          created_at: DateTime.t(),
          started_at: nil | DateTime.t(),
          ended_at: nil | DateTime.t(),
          incarnation_id: nil | String.t(),
          terminal_reason:
            nil
            | :room_start_failed
            | :session_start_failed
            | :startup_unknown
            | :api_hangup
            | :agent_hangup
            | :remote_hangup
            | :maximum_duration_reached
            | :no_key_pressed
        }
end
