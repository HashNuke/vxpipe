defmodule Vxpipe.CallEngine.RoomAuthority.DataWait do
  @moduledoc """
  Reserves one foreground wait before dispatch. Timers belong to attempts,
  so a transfer can retire playback without restarting or spending a retry.
  """
  alias Vxpipe.CallEngine.CallVariables
  alias Vxpipe.CallEngine.Guardrails.Deadline

  alias Vxpipe.CallEngine.RoomAuthority.{
    CallerIdle,
    CallerMessages,
    Client,
    DataInput,
    DataPlayback,
    DataRetry,
    VariableUpdates
  }

  @derive {Inspect, only: [:id, :deadline]}
  defstruct [
    :id,
    :participant_key,
    :tool_call_id,
    :participant_id,
    :activation_id,
    :connection,
    :deadline,
    :timer,
    :episode,
    :cue,
    audible?: false
  ]

  @identity [
    :tenant_id,
    :room_id,
    :incarnation_id,
    :agent_participant_id,
    :source_participant_id,
    :activation_id,
    :connection_id,
    :attachment,
    :tool_call_id
  ]

  def request(context, delivery \\ :manual)

  def request(context, delivery) when is_map(context) do
    until_ms = Deadline.evaluation(Map.get(context, :deadline_ms), 4_500)

    ctx =
      context
      |> Map.take([
        :command_id,
        :correlation_id,
        :request_origin,
        :native_turn,
        :native_call | @identity
      ])
      |> Map.put(:admit_by, until_ms - 10)
      |> Map.put(:delivery, delivery)

    if complete?(ctx) and Deadline.open?(ctx.admit_by) do
      room = Client.via(ctx.tenant_id, ctx.room_id)
      GenServer.call(room, {:request_data, ctx}, max(1, until_ms - now()))
    else
      {:error, :unavailable}
    end
  catch
    :exit, _ -> {:error, :unavailable}
  end

  def request(_, _), do: {:error, :unavailable}

  defp complete?(ctx) do
    is_map(ctx) and Enum.all?([:admit_by | @identity], &(not is_nil(Map.get(ctx, &1))))
  end

  def failed(attempt) do
    if room = GenServer.whereis(Client.via(attempt.tenant_id, attempt.room_id)),
      do: send(room, {:vxpipe_data_wait, attempt.incarnation_id, attempt.id})

    :ok
  end

  # Keep the writer's request identity even when the tool expires. A late
  # admission must still get a deadline and a delivery-failure decision.
  def admit(state, ctx, from) do
    if complete?(ctx) and active?(state, ctx) and Deadline.open?(ctx.admit_by),
      do: Vxpipe.CallEngine.RoomAuthority.NativeInput.admit(state, ctx, from),
      else: {:reply, {:error, :forbidden}, state}
  end

  def reserve(state, ctx, from) do
    with true <- map_size(state.data_admissions) < 16,
         true <- DataInput.available?(state, ctx, nil),
         writer when is_pid(writer) <- CallVariables.whereis(ctx.incarnation_id) do
      messages = CallerMessages.snapshot(state, ctx)

      ref =
        CallVariables.reserve_data(
          writer,
          Map.put(ctx, :context_complete?, CallerMessages.complete?(messages))
        )

      {:noreply, put_in(state.data_admissions[ref], {:admit, from, ctx, messages})}
    else
      _ -> {:reply, {:error, :forbidden}, state}
    end
  end

  def response(state, ref, msg) do
    {operation, state} = pop_in(state.data_admissions[ref])
    result = :gen_server.check_response(msg, ref)
    handle_response(state, operation, result)
  end

  defp handle_response(state, {:admit, from, ctx, messages}, result) do
    case result do
      {:reply, {:dispatch, attempt}} ->
        admitted(state, from, ctx, %{attempt | caller_messages: CallerMessages.messages(messages)})

      {:reply, reply} ->
        reply(state, from, reply)

      _ ->
        reply(state, from, {:error, :unavailable})
    end
  end

  defp handle_response(state, {:outcome, id, timer, reason}, result) do
    next =
      case Map.fetch(state.data_deadlines, id) do
        {:ok, %{timer: ^timer} = wait} -> resolved(state, wait, reason, result)
        _ -> state
      end

    {:noreply, CallerIdle.reconcile(next)}
  end

  defp reply(state, {:retry, worker, notice}, result) do
    {:noreply, DataRetry.result(state, worker, notice, result)}
  end

  defp reply(state, from, result) do
    GenServer.reply(from, result)
    {:noreply, state}
  end

  defp admitted(state, {:retry, _, notice} = from, ctx, attempt) do
    if DataRetry.current?(state, notice),
      do: attach(state, from, ctx, attempt),
      else: reply(state, from, {:error, :stale})
  end

  defp admitted(state, from, ctx, attempt), do: attach(state, from, ctx, attempt)

  defp attach(state, from, ctx, attempt) do
    wait =
      struct!(
        __MODULE__,
        Map.take(attempt, [
          :id,
          :participant_key,
          :participant_id,
          :activation_id,
          :connection,
          :deadline
        ])
      )

    wait = %{wait | tool_call_id: ctx.tool_call_id, audible?: Map.has_key?(ctx, :retry_event)}

    case Map.get(state.connections, ctx.connection_id) do
      %{attachment: token} when token == ctx.attachment ->
        activate(state, from, ctx, wait, attempt)

      _ ->
        reply(state, from, {:error, :unavailable})
    end
  end

  defp activate(state, from, ctx, wait, attempt) do
    if active?(state, ctx) and DataInput.available?(state, ctx, wait.id) and
         Deadline.open?(ctx.admit_by) and Deadline.open?(wait.deadline) do
      state = schedule(state, wait, wait.deadline - now())
      foreground = DataPlayback.arm(state, Map.fetch!(state.data_deadlines, wait.id), ctx)
      next = DataInput.foreground(state, foreground)
      pid = worker(from)

      next =
        if Map.get(ctx, :delivery) == :reserved,
          do: put_in(next.data_deliveries[Process.monitor(pid)], wait.id),
          else: next

      {:noreply, next} = reply(next, from, {:dispatch, attempt})
      next = if wait.audible?, do: DataPlayback.announced(next, wait.tool_call_id), else: next
      {:noreply, CallerIdle.reconcile(next)}
    else
      DataInput.release(state, wait)
      declined(state, from, wait, attempt)
    end
  end

  # A failed second input check precedes dispatch. The caller still owns
  # the floor, so abandon this unused reservation without a failure prompt.
  defp declined(state, {:retry, _, _} = from, _, _), do: reply(state, from, {:error, :cancelled})

  defp declined(state, from, wait, attempt) do
    state = schedule(state, wait, wait.deadline - now())
    failed(attempt)
    reply(state, from, {:error, :unavailable})
  end

  defp worker({:retry, pid, _notice}), do: pid
  defp worker({pid, _tag}), do: pid

  defp active?(state, ctx) do
    state.startup_ready? and state.pending_participant_transfer == nil and
      state.snapshot.incarnation_id == ctx.incarnation_id and
      VariableUpdates.callable?(state, ctx) and
      state.action_announcement == nil and MapSet.size(state.held_participant_ids) == 0
  end

  # A transferred caller can return to the same binding. Detachment
  # permanently revokes this attachment, including any background timers.
  def detached(state, connection_id) do
    state = DataRetry.detached(state, connection_id)
    state = CallerMessages.detached(state, connection_id)

    Enum.reduce(state.data_deadlines, state, fn
      {id, %{connection: {^connection_id, _}}}, acc -> retire(acc, id)
      _, acc -> acc
    end)
  end

  def timeout(state, id, timer) do
    case Map.fetch(state.data_deadlines, id) do
      {:ok, %{timer: ^timer} = wait} -> resolve(state, wait, :timeout)
      _ -> state
    end
  end

  def worker_down(state, monitor, reason) do
    {id, next} = pop_in(state.data_deliveries[monitor])

    if reason == :normal,
      do: next,
      else: failure(next, next.snapshot.incarnation_id, id)
  end

  def failure(state, incarnation, id) do
    case Map.fetch(state.data_deadlines, id) do
      {:ok, wait} when incarnation == state.snapshot.incarnation_id ->
        resolve(state, wait, :delivery_failed)

      _ ->
        state
    end
  end

  # No retries are needed for a local asynchronous writer request. The
  # answer or its DOWN is correlated independently of the original timer.
  defp resolve(state, wait, reason) do
    operation = {:outcome, wait.id, wait.timer, reason}
    writer = CallVariables.whereis(state.snapshot.incarnation_id)

    cond do
      not is_pid(writer) ->
        retire(state, wait.id)

      Enum.any?(state.data_admissions, fn {_, op} -> op == operation end) ->
        state

      true ->
        activation = VariableUpdates.activation(state, wait)

        ref = CallVariables.resolve_data(writer, wait.id, reason, activation)
        put_in(state.data_admissions[ref], operation)
    end
  end

  defp resolved(state, wait, _, {:reply, {:early, _}}),
    do: schedule(state, wait, wait.deadline - now())

  defp resolved(state, _, :delivery_failed, {:reply, _}), do: state

  defp resolved(state, wait, _, _) do
    if DataPlayback.announcing?(state, wait) and DataPlayback.pending?(state, wait),
      do: state,
      else: retire(state, wait.id)
  end

  defp schedule(state, wait, remaining) do
    if wait.timer, do: Process.cancel_timer(wait.timer)
    timer = :erlang.start_timer(delay(remaining), self(), {:data_window, wait.id, :timeout})
    wait = %{wait | timer: timer}
    next = put_in(state.data_deadlines[wait.id], wait)

    if state.data_wait && state.data_wait.id == wait.id,
      do: %{next | data_wait: %{state.data_wait | timer: timer}},
      else: next
  end

  @doc false
  def delay(remaining) when remaining < 0, do: 0
  def delay(remaining) when remaining > 4_294_967_295, do: 4_294_967_295
  def delay(remaining), do: remaining

  def notice(%{data_wait: %{id: id} = wait} = state, %{request_id: id, status: status})
      when status != :retry do
    if DataPlayback.announcing?(state, wait),
      do: {%{wait | cue: nil}, state},
      else: {wait, DataInput.foreground(state, nil)}
  end

  # A response can replace a failure that is queued but not yet heard.
  def notice(state, %{status: :response, request_id: id}),
    do: {Map.get(state.data_deadlines, id), state}

  def notice(state, _), do: {nil, state}

  # A withdrawn notice cannot release a pending announcement later.
  def discard(%{data_wait: %{id: id}} = state, %{request_id: id, status: status})
      when status != :retry,
      do: DataInput.foreground(state, nil)

  def discard(state, _), do: state

  def accepted(state, %{status: :delivery_failed}), do: state
  def accepted(state, notice), do: retire(state, notice.request_id)

  def consumed(state, notice), do: retire(state, notice.request_id)

  # An edit may supersede a queued response before a deferred agent can
  # start it. Only restore the original gate for the same foreground owner.
  def stale(state, %{notice: %{status: :response}, wait: %__MODULE__{} = wait}) do
    next =
      if restore?(
           state.data_wait == nil,
           VariableUpdates.activation(state, wait) == wait.activation_id,
           state.pending_participant_transfer == nil
         ),
         do: restore(state, wait),
         else: state

    # A previous settlement check may have preceded the edit. Start a
    # fresh check so its older reply cannot retire this restored timer.
    schedule(next, wait, 0)
  end

  def stale(state, _), do: state

  defp restore(state, wait) do
    next = DataInput.foreground(state, wait)

    if wait.audible?,
      do: DataPlayback.announced(next, wait.tool_call_id),
      else: next
  end

  @doc false
  def restore?(true, true, true), do: true
  def restore?(_, _, _), do: false

  defp retire(state, id) do
    {wait, state} = pop_in(state.data_deadlines[id])
    if wait, do: Process.cancel_timer(wait.timer)

    if state.data_wait && state.data_wait.id == id,
      do: DataInput.foreground(state, nil),
      else: state
  end

  defp now, do: System.monotonic_time(:millisecond)
end
