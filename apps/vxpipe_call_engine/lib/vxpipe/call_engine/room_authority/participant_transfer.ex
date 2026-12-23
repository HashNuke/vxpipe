defmodule Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer do
  @moduledoc false

  alias Vxpipe.CallEngine.RoomTransferSupervisor
  alias Vxpipe.CallEngine.Command.{AttachConnection, ParticipantTransferControl}
  alias Vxpipe.CallEngine.TextToSpeechRequest
  alias Vxpipe.CallEngine.Tool.Context
  alias Vxpipe.CallEngine.Tool.ParticipantTransfer.Request

  alias Vxpipe.CallEngine.RoomAuthority.{DataInput, ParticipantLifecycle, SpeechToSpeech, State}

  alias Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.{
    Authorizer,
    Cleanup,
    DestinationParticipant,
    History,
    HumanHandoff,
    HumanPreparation,
    Pending,
    Preparation,
    Progress,
    Verdicts
  }

  @spec room_failed(term(), State.t()) :: State.t()
  def room_failed(reason, %State{pending_participant_transfer: %Pending{} = pending} = state) do
    cause = room_failure_cause(reason, pending, state)
    Progress.publish(pending, :failed, [], state, cause)
    state = History.failed(state, pending.request, cause, :failed)
    Pending.reply(pending, {:error, :unavailable})
    %{state | pending_participant_transfer: nil}
  end

  def room_failed(_reason, %State{} = state), do: state

  defp room_failure_cause(:call_ended, _pending, _state), do: :call_ended

  defp room_failure_cause(_reason, %Pending{handoff: %{failure: cause}}, _state), do: cause

  defp room_failure_cause({:media_policy_enforcer_unavailable, enforcer, _reason}, pending, state) do
    case Map.get(state.connections, pending.destination_connection_id) do
      %{speech_to_text: %{capability: ^enforcer}} -> :destination_speech_to_text_unavailable
      %{speech_to_text: %{ingress: ^enforcer}} -> :destination_speech_to_text_unavailable
      _other -> :source_authority_changed
    end
  end

  defp room_failure_cause(_reason, _pending, _state), do: :source_authority_changed

  @spec begin(Request.t(), GenServer.from() | nil, State.t()) ::
          {:noreply, State.t()} | {:reply, {:error, :rejected | :unavailable}, State.t()}
  def begin(%Request{}, _from, %State{action_announcement: pending} = state)
      when not is_nil(pending), do: {:reply, {:error, :rejected}, state}

  # A room-originated press has no tool verdict. Its worker checks the sending
  # activation before allocating a destination, inside this attempt's deadline.
  def begin(%Request{trigger: %Vxpipe.CallEngine.KeypadPress{}} = request, nil, state),
    do: begin_admitted(request, nil, state)

  def begin(%Request{trigger: %Vxpipe.CallEngine.EntryHandoff{}} = request, nil, state),
    do: begin_admitted(request, nil, state)

  def begin(%Request{trigger: :model} = request, from, %State{} = state) do
    case Verdicts.consume(state, request) do
      {:ok, admitted, state} -> begin_admitted(admitted, from, state)
      {:error, _fence, state} -> {:reply, {:error, :rejected}, state}
    end
  end

  def begin(%Request{}, _from, state), do: {:reply, {:error, :rejected}, state}

  def resume_after_announcement(%Request{} = request, from, %State{} = state) do
    if Verdicts.current_after_announcement?(state, request) do
      begin_admitted(%{request | announcement: nil}, from, state)
    else
      {:reply, {:error, :rejected}, state}
    end
  end

  defp begin_admitted(
         %Request{announcement: text} = request,
         from,
         %State{} = state
       )
       when is_binary(text),
       do: Vxpipe.CallEngine.RoomAuthority.ActionAnnouncement.transfer(request, from, state)

  defp begin_admitted(
         %Request{} = request,
         from,
         %State{pending_participant_transfer: nil} = state
       ) do
    with :ok <- Authorizer.authorize(request, state),
         {:ok, state} <- reserve_entry_wait(request, state) do
      timeout_ms = attempt_timeout(request, state.participant_transfer_runtime.plan)
      deadline_ms = System.monotonic_time(:millisecond) + timeout_ms
      start_preparation(request, from, deadline_ms, state)
    else
      {:error, :rejected} -> {:reply, {:error, :rejected}, state}
    end
  end

  defp begin_admitted(_request, _from, state), do: {:reply, {:error, :rejected}, state}

  defp reserve_entry_wait(%Request{trigger: %Vxpipe.CallEngine.EntryHandoff{}} = request, state) do
    plan = state.participant_transfer_runtime.plan

    if plan.phone_handler do
      timeout = attempt_timeout(request, plan)

      case Vxpipe.CallEngine.CallLifecycle.allow_entry_wait(state.call_lifecycle, timeout) do
        {:ok, deadline} -> {:ok, %{state | startup: %{state.startup | deadline_ms: deadline}}}
        _ -> {:error, :rejected}
      end
    else
      {:ok, state}
    end
  end

  defp reserve_entry_wait(_, state), do: {:ok, state}

  defp attempt_timeout(
         %Request{trigger: %Vxpipe.CallEngine.EntryHandoff{}, destination_flow_key: key},
         plan
       ) do
    case Map.fetch!(plan.participants, key) do
      # Reserve bounded preparation and media setup time outside staff ringing.
      %{kind: :human, connection: connection} -> (connection.ring_timeout_ms || 30_000) + 10_000
      _ -> plan.transfer_policy.attempt_timeout_ms
    end
  end

  defp attempt_timeout(_, plan), do: plan.transfer_policy.attempt_timeout_ms

  defp start_preparation(request, from, deadline_ms, state) do
    attempt_id = Vxpipe.CallEngine.Id.generate(:transfer_attempt)
    # Reserve the destination's participant generation before the worker exists,
    # so cancellation can name exactly this attempt's participant.
    request = %{
      request
      | destination_generation: Vxpipe.CallEngine.ParticipantSupervisor.new_generation()
    }

    destination =
      Map.fetch!(
        state.participant_transfer_runtime.plan.participants,
        request.destination_flow_key
      )

    previously_activated? =
      MapSet.member?(state.activated_agent_participant_ids, destination.participant_id)

    destination = DestinationParticipant.materialize(destination, previously_activated?)
    state = History.started(state, request)

    case RoomTransferSupervisor.prepare(
           request.incarnation_id,
           request,
           state.participant_transfer_runtime,
           destination,
           not previously_activated?,
           %{
             attempt_id: attempt_id,
             deadline_ms: deadline_ms,
             retiring_destination:
               Map.get(state.participant_supervisors, destination.participant_id)
           }
         ) do
      {:ok, task} ->
        remaining_ms = max(deadline_ms - System.monotonic_time(:millisecond), 0)

        timer =
          Process.send_after(
            self(),
            {:vxpipe_participant_transfer_deadline, task.ref},
            remaining_ms
          )

        pending = %Pending{
          attempt_id: attempt_id,
          deadline_ms: deadline_ms,
          from: from,
          request: request,
          task: task,
          timer: timer
        }

        held =
          MapSet.new(state.connections, fn {_id, connection} -> connection.participant_id end)

        state =
          SpeechToSpeech.hold(%{
            state
            | pending_participant_transfer: pending,
              held_participant_ids: held
          })

        state = Vxpipe.CallEngine.RoomAuthority.DataRetry.cancel(state)
        state = DataInput.foreground(state, nil)
        Progress.publish(pending, :preparing, [], state)
        {:noreply, state}

      {:error, :unavailable} ->
        state = History.failed(state, request, :preparation_supervisor_unavailable)
        {:reply, {:error, :unavailable}, state}
    end
  end

  @spec attach_connection(
          AttachConnection.t(),
          pid(),
          pid(),
          pid() | nil,
          reference(),
          boolean(),
          State.t()
        ) ::
          :unhandled
          | {:handled, {:reply, tuple() | {:error, Vxpipe.CallEngine.Error.t()}, State.t()}}
  def attach_connection(
        command,
        caller,
        subscriber,
        output_sink,
        room_monitor,
        source_control?,
        %State{} = state
      ) do
    HumanHandoff.attach_connection(
      command,
      caller,
      subscriber,
      output_sink,
      room_monitor,
      source_control?,
      state
    )
  end

  @spec control(ParticipantTransferControl.t(), pid(), State.t()) ::
          {:reply, :ok | {:error, Vxpipe.CallEngine.Error.t()}, State.t()}
  def control(%ParticipantTransferControl{} = command, caller, %State{} = state) do
    HumanHandoff.control(command, caller, state)
  end

  def progress(
        reference,
        progress,
        %State{pending_participant_transfer: %Pending{task: %Task{ref: reference}} = pending} =
          state
      ) do
    Progress.publish(pending, progress.phase, progress.blockers, state)
    {:noreply, state}
  end

  def progress(_reference, _progress, state), do: {:noreply, state}

  @spec prepared(reference(), Preparation.t(), State.t()) :: {:noreply, State.t()}
  def prepared(
        reference,
        %Preparation{} = preparation,
        %State{pending_participant_transfer: %Pending{task: %Task{ref: reference}} = pending} =
          state
      ) do
    cond do
      deadline_elapsed?(pending) ->
        HumanHandoff.failed(%{pending | preparation: preparation}, :deadline_elapsed, state)

      Authorizer.authorize(pending.request, state) != :ok ->
        HumanHandoff.failed(
          %{pending | preparation: preparation},
          :source_authority_changed,
          state
        )

      true ->
        HumanHandoff.prepared(pending, preparation, state)
    end
  end

  @spec prepared(reference(), HumanPreparation.t(), State.t()) :: {:noreply, State.t()}
  def prepared(
        reference,
        %HumanPreparation{} = preparation,
        %State{pending_participant_transfer: %Pending{task: %Task{ref: reference}} = pending} =
          state
      ) do
    cond do
      deadline_elapsed?(pending) ->
        pending = %{pending | preparation: preparation}
        HumanHandoff.failed(pending, :deadline_elapsed, state)

      Authorizer.authorize(pending.request, state) != :ok ->
        pending = %{pending | preparation: preparation}
        HumanHandoff.failed(pending, :source_authority_changed, state)

      true ->
        HumanHandoff.prepared(pending, preparation, state)
    end
  end

  def prepared(_reference, %Preparation{} = preparation, %State{} = state) do
    Cleanup.discard(preparation, state)
    {:noreply, state}
  end

  def prepared(_reference, %HumanPreparation{} = preparation, %State{} = state) do
    Cleanup.discard(preparation, state)
    {:noreply, state}
  end

  @spec playback(pid(), TextToSpeechRequest.t(), atom() | tuple(), State.t()) ::
          :unhandled | {:handled, {:noreply, State.t()}}
  def playback(capability, %TextToSpeechRequest{} = request, status, %State{} = state) do
    HumanHandoff.playback(capability, request, status, state)
  end

  @spec text_to_speech_unavailable(pid(), State.t()) ::
          :unhandled | {:handled, {:noreply, State.t()}}
  def text_to_speech_unavailable(capability, %State{} = state) do
    HumanHandoff.unavailable(capability, state)
  end

  def speech_to_text_unavailable(capability, identity, %State{} = state) do
    HumanHandoff.speech_to_text_unavailable(capability, identity, state)
  end

  @spec worker_failed(reference(), History.failure_cause(), State.t()) ::
          {:noreply, State.t()}
  def worker_failed(
        reference,
        reason,
        %State{pending_participant_transfer: %Pending{task: %Task{ref: reference}} = pending} =
          state
      ) do
    HumanHandoff.failed(pending, reason, state)
  end

  def worker_failed(_reference, _reason, state), do: {:noreply, state}

  @spec deadline_elapsed(reference(), State.t()) :: {:noreply, State.t()}
  def deadline_elapsed(
        reference,
        %State{pending_participant_transfer: %Pending{task: %Task{ref: reference}} = pending} =
          state
      ) do
    HumanHandoff.deadline(pending, state)
  end

  def deadline_elapsed(_reference, %State{} = state), do: {:noreply, state}

  @spec worker_down(reference(), term(), State.t()) :: {:handled, State.t()} | :unhandled
  def worker_down(
        reference,
        _reason,
        %State{pending_participant_transfer: %Pending{task: %Task{ref: reference}}} =
          state
      ) do
    Vxpipe.CallEngine.Telemetry.transfer_worker_stop(:unexpected)
    {:noreply, state} = worker_failed(reference, :preparation_process_down, state)
    {:handled, state}
  end

  def worker_down(reference, _reason, %State{} = state) do
    case Enum.find(state.pending_agent_teardowns, fn {_pid, teardown} ->
           Map.get(teardown, :speech_monitor) == reference
         end) do
      {capability, teardown} ->
        {:handled, retire_source(state, capability, teardown.participant_id)}

      nil ->
        HumanHandoff.capability_down(reference, state)
    end
  end

  @spec connection_down(String.t(), State.t()) :: :unhandled | {:handled, State.t()}
  def connection_down(connection_id, %State{} = state) do
    HumanHandoff.connection_down(connection_id, state)
  end

  @spec teardown_source(State.t(), pid(), Context.t()) :: State.t()
  def teardown_source(%State{} = state, capability, %Context{} = context)
      when is_pid(capability) do
    retire_source(state, capability, context.agent_participant_id)
  end

  def retire_source(state, capability, source_id) do
    state = Verdicts.drop_for_participant(state, source_id)

    state =
      if state.speech_to_speech_capability != nil and
           state.speech_to_speech_capability.pid == capability do
        state = SpeechToSpeech.stop(state)

        case state.speech_to_speech_runtime do
          %{participant_id: ^source_id} -> %{state | speech_to_speech_runtime: nil}
          _other -> state
        end
      else
        state
      end

    case Map.pop(state.pending_agent_teardowns, capability) do
      {%{participant_id: ^source_id, participant_supervisor: supervisor} = retiring, pending} ->
        if monitor = Map.get(retiring, :speech_monitor) do
          Process.demonitor(monitor, [:flush])
        end

        state =
          ParticipantLifecycle.release_and_retire(state, source_id, supervisor, stop: :async)

        %{state | pending_agent_teardowns: pending}

      {_missing_or_stale, _pending} ->
        state
    end
  end

  @spec note_denied(State.t(), map()) :: State.t()
  def note_denied(%State{} = state, %Request{} = request) do
    if Authorizer.authorize(request, state) == :ok do
      History.failed(state, request, :transfer_guardrail_blocked)
    else
      state
    end
  end

  def note_denied(%State{} = state, _note), do: state

  @spec promote_connection_after_source_exit(State.t(), String.t()) :: State.t()
  def promote_connection_after_source_exit(%State{} = state, participant_id)
      when is_binary(participant_id) do
    case Map.pop(state.pending_connection_promotions, participant_id) do
      {%{attachment: attachment, attempt_id: attempt_id, connection: connection}, pending} ->
        send(connection, {:vxpipe_transfer_main_media, attempt_id, attachment})
        %{state | pending_connection_promotions: pending}

      {nil, _pending} ->
        state
    end
  end

  defp deadline_elapsed?(pending) do
    System.monotonic_time(:millisecond) >= pending.deadline_ms
  end
end
