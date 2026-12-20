defmodule Vxpipe.CallEngine.DataRequest.Notice do
  @moduledoc "A routing-only room event. The writer holds the payload until queue admission."
  @derive {Inspect, only: [:event_id]}
  @enforce_keys [
    :writer,
    :incarnation_id,
    :event_id,
    :request_id,
    :participant_key,
    :participant_id,
    :activation_id,
    :connection,
    :caller_id,
    :status
  ]
  defstruct @enforce_keys ++ [retry_scheduled?: false]

  # Earlier platform notices have no scheduling field. Only a positive
  # decision from the writer can turn a status into a retry announcement.
  def scheduled?(%{retry_scheduled?: true}), do: true
  def scheduled?(_), do: false

  def new(attempt, event) do
    %__MODULE__{
      writer: self(),
      incarnation_id: attempt.incarnation_id,
      event_id: event.event_id,
      request_id: attempt.id,
      participant_key: attempt.participant_key,
      participant_id: attempt.participant_id,
      activation_id: Map.get(event, :recipient_activation_id) || attempt.activation_id,
      connection: attempt.connection,
      caller_id: attempt.caller_id,
      status: Map.get(event, :status, :response),
      retry_scheduled?: Map.get(event, :retry_scheduled?, false)
    }
  end
end
