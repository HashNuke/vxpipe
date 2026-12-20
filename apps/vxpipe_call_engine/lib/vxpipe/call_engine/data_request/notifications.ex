defmodule Vxpipe.CallEngine.DataRequest.Notifications do
  @moduledoc "Keeps pending delivery and the replayable response receipt in sync."
  alias Vxpipe.AgentRuntime.Input
  alias Vxpipe.CallEngine.DataRequest.{Notice, ReceiptRecorder}

  def enqueue(ledger, key, event) do
    attempt = Map.fetch!(ledger.attempts, event.request_id)
    notice = Notice.new(attempt, event)
    if is_pid(ledger.room), do: send(ledger.room, {:vxpipe_data_request, notice})
    put_in(ledger.pending[event.event_id], {key, Map.put(event, :queue_token, make_ref())})
  end

  def deliver(state, %Notice{retry_scheduled?: true} = notice, action, room)
      when state.requests.room == room and action in [:cancel_retry, :stop_retry] do
    with {:ok, owner} <- Map.fetch(state.requests.owners, notice.participant_id),
         true <- owner.activation_id == notice.activation_id,
         true <- state.requests.connection == notice.connection,
         {:ok, life} <- end_retry(state.requests, notice, owner.lifecycle, action) do
      next = put_in(state.requests.owners[notice.participant_id].lifecycle, life)
      next = update_in(next.requests.accepted, &Map.delete(&1, notice.event_id))
      {:ok, stop_retry(next, notice, action)}
    else
      _ -> {{:error, :stale}, state}
    end
  end

  def deliver(state, %Notice{event_id: id} = notice, {:accept, token}, room)
      when state.requests.room == room and is_reference(token) do
    case Map.fetch(state.requests.accepted, id) do
      {:ok, {^token, ^notice}} ->
        if current?(state.requests, notice) do
          {:ok, state}
        else
          {{:error, :stale}, update_in(state.requests.accepted, &Map.delete(&1, id))}
        end

      _ ->
        pending(state, notice, {:accept, token}, room)
    end
  end

  # Queue acknowledgement is retryable until actual dispatch. A deferred
  # turn may still lose its authority before it reaches the provider.
  def deliver(state, %Notice{event_id: id} = notice, {:consumed, token}, room)
      when state.requests.room == room and is_reference(token) do
    case Map.fetch(state.requests.accepted, id) do
      {:ok, {^token, ^notice}} ->
        next = update_in(state.requests.accepted, &Map.delete(&1, id))
        {:ok, next |> close_wait(notice) |> discard_replacement(notice)}

      _ ->
        {{:error, :stale}, state}
    end
  end

  # A native provider may explicitly defer after queue acceptance. If a
  # handoff follows, no one has heard this failure. Leave the timer open.
  def deliver(state, %Notice{event_id: id, status: :delivery_failed} = notice, :withdraw, room)
      when state.requests.room == room do
    case Map.fetch(state.requests.accepted, id) do
      {:ok, {_, ^notice}} ->
        next = update_in(state.requests.accepted, &Map.delete(&1, id))
        {:ok, close_wait(next, notice, :waiting)}

      _ ->
        pending(state, notice, :withdraw, room)
    end
  end

  def deliver(state, %Notice{} = notice, action, room), do: pending(state, notice, action, room)

  defp end_retry(
         _,
         %{event_id: event, request_id: id},
         %{scheduled: event, id: id} = life,
         action
       )
       when not is_nil(event) do
    {:ok, %{life | scheduled: nil, wait: if(action == :stop_retry, do: :timeout)}}
  end

  # A caller interruption can reach the room before the writer's admission
  # reply. Its worker never receives the request. Retain the reserved ID as
  # a tombstone, and restore the old expired window and its attempt count.
  defp end_retry(
         ledger,
         %{event_id: event, request_id: id, participant_id: participant},
         %{issued_by: event, wait: :waiting, pending: true} = life,
         :cancel_retry
       )
       when not is_nil(event) do
    with {:ok, %{participant_id: ^participant} = old} <- Map.fetch(ledger.attempts, id) do
      {:ok,
       %{
         life
         | id: id,
           deadline: old.deadline,
           wait: nil,
           pending: false,
           issued_by: nil,
           attempts: life.attempts - 1
       }}
    end
  end

  defp end_retry(_, _, _, _), do: :stale

  defp stop_retry(state, _, :cancel_retry), do: state

  # Speech failed or the worker could not start. Return control once, with
  # the normal tools and no authority to retry the expired attempt.
  defp stop_retry(state, notice, :stop_retry),
    do: fallback(state, notice.request_id, notice.activation_id)

  def fallback(state, request_id, activation_id) do
    event = %{
      request_id: request_id,
      event_id: Vxpipe.CallEngine.Id.generate(:event),
      recipient_activation_id: activation_id,
      status: :timeout
    }

    update_in(state.requests, &enqueue(&1, nil, event))
  end

  # A revocation racing dispatch replaces the unstarted status. When
  # dispatch actually won, drop only that replacement, never a later change
  # to an established Boolean decision.
  defp discard_replacement(state, %{status: status, request_id: id})
       when status in [:timeout, :delivery_failed] do
    withdraw(state, fn
      %{request_id: ^id, status: :invalidated, changes: changes} -> map_size(changes) == 0
      _ -> false
    end)
  end

  defp discard_replacement(state, _), do: state

  defp close_wait(state, notice, replacement \\ nil) do
    update_in(state.requests.owners[notice.participant_id].lifecycle, fn life ->
      if life.id == notice.request_id and
           (life.wait == notice.status or (life.wait == :withdrawn and notice.status == :response)),
         do: %{
           life
           | wait: if(life.deadline > System.monotonic_time(:millisecond), do: replacement)
         },
         else: life
    end)
  end

  defp current?(ledger, notice) do
    owner = Map.fetch!(ledger.owners, notice.participant_id)
    life = owner.lifecycle

    ledger.connection == notice.connection and life.id == notice.request_id and
      owner.activation_id == notice.activation_id and
      (not notice.retry_scheduled? or life.scheduled == notice.event_id) and
      (notice.status != :response or is_boolean(life.success)) and
      (notice.status not in [:delivery_failed, :timeout] or life.wait == notice.status)
  end

  defp pending(state, notice, action, room) do
    ledger = state.requests

    with true <- room == ledger.room,
         {:ok, {_, event}} <- Map.fetch(ledger.pending, notice.event_id),
         {:ok, attempt} <- Map.fetch(ledger.attempts, event.request_id),
         true <- notice === Notice.new(attempt, event) do
      if action == :withdraw or current?(ledger, notice) do
        perform(state, notice, action, event, attempt)
      else
        {{:error, :stale}, settle(state, notice.event_id, :superseded_at)}
      end
    else
      _ -> {{:error, :stale}, state}
    end
  end

  defp perform(state, notice, :withdraw, _, _) do
    # A transport failure that never reached this participant must not
    # consume a timeout they could receive on return.
    replacement = if notice.status == :delivery_failed, do: :waiting
    {:ok, state |> settle(notice.event_id, :superseded_at) |> close_wait(notice, replacement)}
  end

  # Reading the payload is retryable. Only acknowledge after the room has
  # retained it. Lost acknowledgements may repeat with the same ticket.
  defp perform(state, notice, {:accept, token}, %{queue_token: token}, _)
       when state.requests.connection == notice.connection do
    next = put_in(state.requests.accepted[notice.event_id], {token, notice})
    {:ok, settle(next, notice.event_id, :queued_at)}
  end

  defp perform(state, notice, :prepare, event, attempt) do
    with true <- state.requests.connection == notice.connection,
         {:ok, input} <- input(state, attempt, event) do
      {{:ok, input, event.queue_token}, state}
    else
      _ -> {{:error, :stale}, settle(state, notice.event_id, :superseded_at)}
    end
  end

  defp perform(state, _, _, _, _), do: {{:error, :stale}, state}

  defp input(state, attempt, %{status: status} = event) do
    life = Map.fetch!(state.requests.owners, attempt.participant_id).lifecycle
    remaining = max(0, life.limit - life.attempts)

    data = %{
      "event_id" => event.event_id,
      "request_id" => attempt.id,
      "outcome" => Atom.to_string(status),
      "retries_remaining" => remaining,
      "retry_eligible" => life.retry_mode == :agent and status == :timeout and remaining > 0
    }

    data =
      if life.scheduled == event.event_id, do: Map.put(data, "retry_scheduled", true), else: data

    Input.platform(:data_request_status, data, :listener)
  end

  defp input(state, attempt, event) do
    grants = Map.fetch!(state.grants, attempt.participant_id)

    changes =
      Map.filter(event.changes, fn {section, _} -> readable?(Map.get(grants, section)) end)

    data = %{
      "event_id" => event.event_id,
      "request_id" => attempt.id,
      "global_revision" => event.global_revision,
      "changes" => changes
    }

    field = attempt.binding.settings.success_field

    data =
      if Map.has_key?(changes, field.section),
        do: Map.put(data, "success", event.success),
        else: data

    Input.platform(:call_variables_updated, data, :listener)
  end

  @doc false
  def readable?(:read), do: true
  def readable?(:read_write), do: true
  def readable?(_), do: false

  def track(ledger, digest, %{queued_at: nil, superseded_at: nil} = receipt) do
    attempt = Map.fetch!(ledger.attempts, receipt.request_id)
    ReceiptRecorder.submit(ledger.source, attempt.binding.destination, digest, receipt)
  end

  def track(_ledger, _digest, _settled), do: :ok

  def withdraw(state, predicate) do
    Enum.reduce(state.requests.pending, state, fn {id, {_, event}}, acc ->
      if predicate.(event), do: settle(acc, id, :superseded_at), else: acc
    end)
  end

  defp settle(state, id, result) do
    case pop_in(state.requests.pending[id]) do
      {nil, state} ->
        state

      {{nil, _}, state} ->
        state

      {{key, event}, state} ->
        attempt = Map.fetch!(state.requests.attempts, event.request_id)
        {digest, receipt} = Map.fetch!(state.requests.receipts, key)
        receipt = Map.replace!(receipt, result, DateTime.utc_now(:microsecond))

        ReceiptRecorder.submit(
          state.requests.source,
          attempt.binding.destination,
          digest,
          receipt
        )

        put_in(state.requests.receipts[key], {digest, receipt})
    end
  end
end
