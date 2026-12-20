defmodule Vxpipe.CallEngine.DataRequest.Window do
  @moduledoc """
  Decides who wins the race between a callback, delivery failure and
  the original deadline. Only the room can resolve the current activation.
  """
  alias Vxpipe.CallEngine.DataRequest.{Lifecycle, Notifications, Revocation}
  alias Vxpipe.CallEngine.Id

  def finish(%{room: room} = ledger, id, room, activation, reason)
      when is_pid(room) and reason in [:timeout, :delivery_failed] do
    with {:ok, attempt} <- Map.fetch(ledger.attempts, id),
         {:ok, %{lifecycle: %{id: ^id} = life} = owner} <-
           Map.fetch(ledger.owners, attempt.participant_id),
         true <- open?(life.wait, reason),
         :ok <- Revocation.callback(ledger, attempt) do
      remaining = life.deadline - System.monotonic_time(:millisecond)

      case result(reason, remaining > 0) do
        :early -> {{:early, remaining}, ledger}
        outcome -> settle(ledger, owner, attempt, activation, outcome)
      end
    else
      _ -> {:settled, ledger}
    end
  end

  def finish(ledger, _, _, _, _), do: {:settled, ledger}

  @doc false
  def open?(:waiting, _), do: true
  def open?(:withdrawn, :timeout), do: true
  def open?(_, _), do: false

  @doc false
  def result(_, false), do: :timeout
  def result(:timeout, true), do: :early
  def result(:delivery_failed, true), do: :delivery_failed

  # No listener on this activation. A delivery failure cannot consume
  # the original deadline if the same participant later returns.
  defp settle(ledger, _, _, nil, :delivery_failed), do: {:settled, ledger}

  defp settle(ledger, owner, attempt, activation, outcome) do
    life = owner.lifecycle
    event_id = Id.generate(:event)
    retry? = Lifecycle.schedule?(life, outcome, activation == attempt.activation_id)

    life = %{
      life
      | wait: if(is_binary(activation), do: outcome),
        scheduled: if(retry?, do: event_id),
        pending: life.pending and outcome == :delivery_failed
    }

    next =
      put_in(ledger.owners[attempt.participant_id], %{
        owner
        | lifecycle: life,
          activation_id: activation || owner.activation_id
      })

    if is_binary(activation) do
      event = %{
        request_id: attempt.id,
        event_id: event_id,
        retry_scheduled?: retry?,
        recipient_activation_id: activation,
        status: outcome
      }

      {:notified, Notifications.enqueue(next, nil, event)}
    else
      {:settled, next}
    end
  end
end
