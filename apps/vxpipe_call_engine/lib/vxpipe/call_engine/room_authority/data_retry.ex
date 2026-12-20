defmodule Vxpipe.CallEngine.RoomAuthority.DataRetry do
  @moduledoc """
  A timed-out lookup can give its agent one turn to explain an automatic
  retry. Keep input open until the notice plays and a quiet second elapses.
  Only this room may redeem the writer's single-use timeout event.
  """
  alias Vxpipe.CallEngine.{CallVariables, Id}
  alias Vxpipe.CallEngine.AgentRuntime.Coordinator
  alias Vxpipe.CallEngine.DataRequest.Dispatch
  alias Vxpipe.CallEngine.RoomAuthority.{AgentOutput, CallerIdle, DataWait, VariableUpdates}

  @quiet_ms 1_000
  @notice_budget_ms 15_000
  @derive {Inspect, only: [:phase]}
  defstruct [:notice, :phase, :timer, :speaker, :command, :turn, :until, rejected?: false]

  def enqueue(
        %{data_wait: %{id: id, activation_id: activation}} = state,
        %{request_id: id, activation_id: activation, retry_scheduled?: true} = notice
      ) do
    %{state | data_retry: %__MODULE__{notice: notice, phase: :queued}}
  end

  def enqueue(state, _), do: state

  def current?(%{data_retry: %{notice: notice}}, notice), do: true
  def current?(_, %{retry_scheduled?: true}), do: false
  def current?(_, _), do: true

  def started(
        %{data_retry: %{notice: notice, phase: :queued} = retry} = state,
        %{notice: notice, command: command},
        pid
      ) do
    pending = %{retry | speaker: pid, command: command, until: now() + @notice_budget_ms}
    arm(state, pending, :announcing, @notice_budget_ms)
  end

  def started(state, %{notice: %{retry_scheduled?: true} = notice, command: nil}, pid) do
    send(pid, {:vxpipe_retry_done, self(), notice.event_id})
    state
  end

  def started(state, _, _), do: state

  defp now, do: System.monotonic_time(:millisecond)

  defp arm(state, retry, phase, delay) do
    if retry.timer, do: Process.cancel_timer(retry.timer)
    timer = :erlang.start_timer(delay, self(), :data_retry)
    %{state | data_retry: %{retry | phase: phase, timer: timer}}
  end

  def completed(
        %{data_retry: %{phase: :announcing, command: command}} = state,
        %{command: command} = turn
      )
      when not is_nil(command) do
    announced(
      state,
      complete?(
        Map.get(turn, :spoken?, false),
        Map.get(turn, :incomplete?, false),
        turn.output_retired?
      )
    )
  end

  def completed(state, _), do: state

  @doc false
  def complete?(true, false, false), do: true
  def complete?(_, _, _), do: false

  def retired(
        %{data_retry: %{phase: :announcing, command: command}} = state,
        %{command: command}
      )
      when not is_nil(command), do: stop(state)

  def retired(state, _), do: state

  def native_started(
        %{data_retry: %{phase: phase, command: nil, speaker: pid} = retry} = state,
        pid,
        turn
      )
      when phase in [:announcing, :quiet] do
    # A continuous provider may split the same notice into several bursts.
    # Each new burst needs a fresh quiet period, within the original budget.
    retry = %{retry | turn: {turn.provider_turn, turn.source_sequence}}
    arm(state, retry, :announcing, max(0, retry.until - now()))
  end

  # A late burst can start while the writer reserves the next window.
  # The earlier quiet period is no longer sufficient.
  def native_started(%{data_retry: %{phase: :admitting, speaker: pid}} = state, pid, _),
    do: cancel(state)

  def native_started(state, _, _), do: state

  # Several calls can belong to a single provider reply. Keep the tool
  # restriction for that whole reply even after its first failed proposal.
  def native_rejected(%{data_retry: nil} = state, _), do: state

  def native_rejected(%{data_retry: retry} = state, id)
      when not is_nil(id) and retry.notice.event_id != id, do: state

  def native_rejected(%{data_retry: %{phase: :admitting}} = state, _), do: cancel(state)
  def native_rejected(state, _), do: put_in(state.data_retry.rejected?, true)

  def native_interrupted(%{data_retry: %{speaker: pid, turn: {id, sequence}}} = state, pid, %{
        provider_turn: id,
        source_sequence: sequence
      }),
      do: cancel(state)

  def native_interrupted(state, _, _), do: state

  def native_played(
        %{
          data_retry: %{
            phase: :announcing,
            speaker: pid,
            notice: %{event_id: id},
            turn: {turn, sequence}
          }
        } = state,
        pid,
        id,
        turn,
        sequence,
        played
      ) do
    announced(state, is_integer(played) and played > 0)
  end

  def native_played(state, _, _, _, _, _), do: state

  defp announced(state, true) do
    if now() < state.data_retry.until,
      do: arm(state, state.data_retry, :quiet, @quiet_ms),
      else: stop(state)
  end

  defp announced(state, false), do: stop(state)

  def detached(%{data_retry: %{notice: %{connection: {id, _}}}} = state, id), do: cancel(state)
  def detached(state, _), do: state

  def cancel(%{data_retry: nil} = state), do: state
  def cancel(state), do: release(state, :cancel_retry)

  def discard(%{data_retry: %{notice: notice}} = state, notice), do: cancel(state)
  def discard(state, _), do: state

  def lost(%{data_retry: %{notice: notice}} = state, notice), do: stop(state)
  def lost(state, _), do: state

  defp stop(state), do: release(state, :stop_retry)

  defp release(%{data_retry: retry} = state, action) do
    if action != :dispatched, do: notify(retry.notice, action)
    if retry.timer, do: Process.cancel_timer(retry.timer)

    if is_nil(retry.command) and is_pid(retry.speaker),
      do: send(retry.speaker, {:vxpipe_retry_done, self(), retry.notice.event_id})

    %{state | data_retry: nil}
  end

  defp notify(notice, action) do
    CallVariables.finish_retry(notice.writer, notice, action)
  catch
    :exit, _ -> :ok
  end

  def deadline(%{data_retry: %{timer: timer, phase: :announcing} = retry} = state, timer) do
    if is_nil(retry.command),
      do: send(retry.speaker, {:vxpipe_retry_expired, self(), retry.notice.event_id, retry.turn})

    state = stop(state)

    if retry.command do
      Coordinator.retire_data_event(retry.speaker, retry.command)
      state |> AgentOutput.retire_lost_turn(retry.command) |> CallerIdle.reconcile()
    else
      CallerIdle.reconcile(state)
    end
  end

  def deadline(%{data_retry: %{timer: timer, phase: :quiet, rejected?: true}} = state, timer),
    do: state |> stop() |> CallerIdle.reconcile()

  def deadline(%{data_retry: %{timer: timer, phase: :quiet} = retry} = state, timer) do
    if ready?(state, retry) do
      start(state, retry.notice) |> CallerIdle.reconcile()
    else
      state |> cancel() |> CallerIdle.reconcile()
    end
  end

  def deadline(state, _), do: state

  defp ready?(state, retry) do
    notice = retry.notice
    {id, token} = notice.connection
    capability = state.text_capability || state.speech_to_speech_capability

    VariableUpdates.activation(state, notice) == notice.activation_id and
      match?(%{admission: :main, attachment: ^token}, Map.get(state.connections, id)) and
      is_map(capability) and GenServer.whereis(capability.pid) == retry.speaker and
      state.data_wait == nil and state.data_playback == nil and
      state.pending_participant_transfer == nil and state.action_announcement == nil and
      map_size(state.agent_turns) == 0 and map_size(state.sts_turns) == 0 and
      map_size(state.sts_tool_calls) == 0 and state.idle_wait == nil
  end

  # Reserve capacity before the single writer can spend a retry. The worker
  # receives the same frozen attempt and is monitored just like a tool call.
  defp start(state, notice) do
    case Dispatch.reserve_retry() do
      {:ok, worker, deadline} ->
        {connection, attachment} = notice.connection

        ctx = %{
          tenant_id: state.snapshot.tenant_id,
          room_id: state.snapshot.room_id,
          incarnation_id: notice.incarnation_id,
          source_participant_id: notice.caller_id,
          agent_participant_id: notice.participant_id,
          activation_id: notice.activation_id,
          connection_id: connection,
          attachment: attachment,
          tool_call_id: Id.generate(:event),
          retry_event: notice.event_id,
          delivery: :reserved,
          admit_by: deadline
        }

        case DataWait.admit(state, ctx, {:retry, worker, notice}) do
          {:noreply, next} ->
            put_in(next.data_retry.phase, :admitting)

          {:reply, _, next} ->
            Dispatch.retry_result(worker, :cancel)
            cancel(next)
        end

      _unavailable ->
        stop(state)
    end
  end

  def result(
        %{data_retry: %{phase: :admitting, notice: notice}} = state,
        worker,
        notice,
        {:dispatch, attempt}
      ) do
    Dispatch.retry_result(worker, {:dispatch, attempt})
    release(state, :dispatched)
  end

  def result(state, worker, notice, {:error, :cancelled}) do
    Dispatch.retry_result(worker, :cancel)
    state |> discard(notice) |> CallerIdle.reconcile()
  end

  def result(state, worker, notice, _) do
    Dispatch.retry_result(worker, :cancel)
    state |> lost(notice) |> CallerIdle.reconcile()
  end
end
