defmodule Vxpipe.Calls.CallDirectorySummary do
  @moduledoc "One payload-free call row for the installation-operator directory."

  @enforce_keys [
    :id,
    :flow_id,
    :flow_name,
    :flow_revision,
    :state,
    :created_at,
    :started_at,
    :ended_at,
    :terminal_reason,
    :archive_state
  ]
  defstruct @enforce_keys ++
              [
                direction: :unknown,
                phone_number: nil,
                local_account_name: nil,
                local_extension: nil
              ]

  @type direction :: :incoming | :outgoing | :web | :unknown

  @type t :: %__MODULE__{
          id: String.t(),
          flow_id: String.t(),
          flow_name: String.t() | nil,
          flow_revision: pos_integer(),
          state: :prepared | :admitting | :running | :ended | :failed,
          created_at: DateTime.t(),
          started_at: DateTime.t() | nil,
          ended_at: DateTime.t() | nil,
          terminal_reason: atom() | nil,
          archive_state: :complete | :incomplete | :unconfirmed,
          direction: direction(),
          phone_number: String.t() | nil,
          local_account_name: String.t() | nil,
          local_extension: String.t() | nil
        }
end
