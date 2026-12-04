defmodule Vxpipe.Calls.CallSummary do
  @moduledoc "A bounded, non-payload-bearing call row for authorized inspection."

  @enforce_keys [
    :id,
    :tenant_key,
    :flow_id,
    :flow_revision,
    :state,
    :created_at,
    :started_at,
    :ended_at,
    :terminal_reason,
    :latest_variable_revision
  ]
  defstruct @enforce_keys ++
              [
                outgoing_outcome: nil,
                dial_submitted_at: nil,
                answered_at: nil,
                dial_ended_at: nil
              ]

  @type t :: %__MODULE__{
          id: String.t(),
          tenant_key: String.t(),
          flow_id: String.t(),
          flow_revision: pos_integer(),
          state: :prepared | :admitting | :running | :ended | :failed,
          created_at: DateTime.t(),
          started_at: DateTime.t() | nil,
          ended_at: DateTime.t() | nil,
          terminal_reason: atom() | nil,
          outgoing_outcome: Vxpipe.Calls.PreparedCall.outgoing_outcome() | nil,
          dial_submitted_at: DateTime.t() | nil,
          answered_at: DateTime.t() | nil,
          dial_ended_at: DateTime.t() | nil,
          latest_variable_revision: non_neg_integer() | nil
        }
end
