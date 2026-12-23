defmodule Vxpipe.CallEngine.RoomAuthority.InputTurns do
  @moduledoc false

  alias Vxpipe.CallEngine.Archive.Recorder, as: ArchiveRecorder
  alias Vxpipe.CallEngine.Command.SendText
  alias Vxpipe.CallEngine.RoomAuthority.{CallerMessages, NativeInput}
  alias Vxpipe.CallEngine.Error
  alias Vxpipe.CallEngine.Diagnostics.CaptureHandoff

  alias Vxpipe.CallEngine.Event.{
    ParticipantTranscription,
    ParticipantTurnCompleted,
    ParticipantTurnStarted
  }

  alias Vxpipe.CallEngine.Provider.SpeechToText.Signal
  alias Vxpipe.CallEngine.Capability.SpeechToText
  alias Vxpipe.CallEngine.{Id, TurnInterrupter}
  alias Vxpipe.CallEngine.RoomAuthority.SpeechToSpeech
  alias Vxpipe.CallEngine.RoomAuthority.STSSourceCutover
  alias Vxpipe.CallEngine.RoomAuthority.SpeechToSpeech.ActivityControl

  alias Vxpipe.CallEngine.RoomAuthority.Entry.Input, as: EntryInput

  alias Vxpipe.CallEngine.RoomAuthority.{
    AgentOutput,
    CallerAnswer,
    CallerIdle,
    CallerSpeechRecovery,
    ConnectionLifecycle,
    EventPublisher,
    FirstMessage,
    State,
    STTAudioAdmission,
    TurnState
  }

  @spec accept_text(struct(), pid(), State.t()) ::
          {:reply, :ok | {:error, Error.t()}, State.t()}
  def accept_text(command, caller, %State{} = state) do
    case ConnectionLifecycle.authorize_text(command, caller, state) do
      {:ok, capability} ->
        if State.caller_input_held?(state, command.participant_id) do
          {:reply, {:error, Error.new(:conversation_held, "Conversation is paused.")}, state}
        else
          accept_authorized_text(command, capability, state)
        end

      {:error, error} ->
        {:reply, {:error, error}, state}
    end
  end

  defp accept_authorized_text(command, capability, state) do
    source_policy = EventPublisher.transcript_source_policy(state, command.participant_id)
    command = %{command | tenant_timezone: state.snapshot.tenant_timezone}
    command = with_model_input(command, TurnState.mode(state), source_policy, state)
    state = CallerIdle.activity(state)

    case AgentOutput.interrupt(command, state) do
      {:ok, state} ->
        case FirstMessage.respond(capability, command, state) do
          {:ok, state} ->
            state =
              state
              |> CallerAnswer.accepted(command)
              |> TurnState.put(command)
              |> emit_participant_text_turn(command)

            {:reply, :ok, state}

          {:error, reason} ->
            {:reply, {:error, agent_busy(reason)}, state}
        end

      {:error, reason} ->
        {:reply, {:error, agent_busy(reason)}, state}
    end
  end

  @spec speech_to_text(pid(), map(), Signal.t(), State.t()) :: State.t()
  def speech_to_text(
        capability,
        identity,
        %Signal{} = signal,
        %State{} = state,
        observation \\ nil
      ) do
    observation =
      case observation do
        %CaptureHandoff{owner: ^capability} -> observation
        _ -> nil
      end

    case ConnectionLifecycle.authorized_speech_to_text(capability, identity, state) do
      {:ok, connection_id, connection} ->
        cond do
          EntryInput.suppress_speech?(state, signal) ->
            state

          STSSourceCutover.private_input_held?(state, connection_id) and signal.kind != :connected ->
            state

          current_native_signal?(signal, connection, state) ->
            state = CallerSpeechRecovery.signal(state, connection_id, signal)

            apply_speech_to_text_signal(
              signal,
              connection_id,
              state.connections[connection_id],
              state,
              observation
            )

          true ->
            state
        end

      :error ->
        state
    end
  end

  defp apply_speech_to_text_signal(
         %Signal{kind: :connected} = signal,
         connection_id,
         %{speech_to_text: %{capability: capability}},
         state,
         _observation
       ) do
    case STSSourceCutover.active?(state) do
      true ->
        state = STSSourceCutover.connected(state, connection_id, capability, signal)
        if STSSourceCutover.native_ready?(state), do: SpeechToSpeech.recover(state), else: state

      false ->
        _ = STTAudioAdmission.synchronize(state, connection_id)
        SpeechToSpeech.recover(state)
    end
  end

  defp apply_speech_to_text_signal(
         %Signal{kind: :turn_started} = signal,
         connection_id,
         connection,
         state,
         observation
       ) do
    begin_audio_turn(signal, connection_id, connection, state, observation)
  end

  defp apply_speech_to_text_signal(
         %Signal{kind: :transcript_updated} = signal,
         connection_id,
         _connection,
         state,
         _observation
       ) do
    update_audio_transcription(signal, connection_id, state)
  end

  defp apply_speech_to_text_signal(
         %Signal{kind: :turn_ended} = signal,
         connection_id,
         connection,
         state,
         observation
       ) do
    if connection.speech_to_text.turn == nil, do: wait_boundary(connection, signal, :ended)
    complete_audio_turn(signal, connection_id, connection, state, observation)
  end

  defp apply_speech_to_text_signal(_signal, _connection_id, _connection, state, _observation),
    do: state

  defp begin_audio_turn(signal, connection_id, connection, state, observation) do
    if State.waiting_for_data?(state) do
      wait_boundary(connection, signal, :started)
      ActivityControl.suppress(state, connection_id, signal)
    else
      admit_audio_turn(signal, connection_id, connection, state, observation)
    end
  end

  # A suppressed onset can still need endpointing after a fast callback.
  defp wait_boundary(%{speech_to_text: %{ingress: pid}}, signal, phase) when is_pid(pid),
    do: send(pid, {:vxpipe_wait_turn, signal.turn_ref, phase})

  defp wait_boundary(_, _, _), do: :ok

  defp admit_audio_turn(signal, connection_id, connection, state, observation) do
    if not State.conversation_held?(state, connection.participant_id) and
         new_policy_session?(connection.speech_to_text.turn, signal) and is_binary(signal.text) do
      state = CallerIdle.activity(state)

      turn = %{
        command_id: Id.generate(:command),
        id: Id.generate(:turn),
        last_text: signal.text,
        lookup: nil,
        agent_mode: TurnState.mode(state),
        policy_revision: signal.policy_revision,
        provider_turn_index: signal.provider_turn_index,
        allocation_generation: signal.allocation_generation,
        turn_ref: signal.turn_ref
      }

      interruption_observation =
        if observation != nil,
          do:
            {observation, signal.allocation_generation, signal.turn_ref, turn.id, turn.command_id}

      case AgentOutput.interrupt(
             audio_turn_interrupter(turn, connection_id, connection),
             state,
             interruption_observation
           ) do
        {:ok, state} ->
          started = %ParticipantTurnStarted{
            id: Id.generate(:event),
            sequence: state.next_sequence,
            tenant_id: state.snapshot.tenant_id,
            room_id: state.snapshot.room_id,
            incarnation_id: state.snapshot.incarnation_id,
            participant_id: connection.participant_id,
            connection_id: connection_id,
            command_id: turn.command_id,
            correlation_id: turn.id,
            modality: :audio,
            occurred_at: DateTime.utc_now(:millisecond)
          }

          state = EventPublisher.publish(state, connection.pid, started)
          _ = observe_turn(observation, turn, :room_turn_started)

          state =
            state
            |> put_connection_turn(connection_id, turn)
            |> NativeInput.external_start(connection_id, turn)
            |> Map.update!(:next_sequence, &(&1 + 1))
            |> ActivityControl.start(connection_id, signal)

          if signal.text == "" do
            state
          else
            emit_participant_transcription(connection_id, turn, signal.text, false, state)
          end

        {:error, _reason} ->
          state
      end
    else
      state
    end
  end

  defp audio_turn_interrupter(turn, connection_id, connection) do
    %TurnInterrupter{
      participant_id: connection.participant_id,
      connection_id: connection_id,
      command_id: turn.command_id,
      correlation_id: turn.id
    }
  end

  defp update_audio_transcription(signal, connection_id, state) do
    connection = Map.fetch!(state.connections, connection_id)
    turn = connection.speech_to_text.turn

    if matching_active_turn?(turn, signal) and is_binary(signal.text) and
         signal.text != turn.last_text do
      turn = %{turn | last_text: signal.text}

      state
      |> put_connection_turn(connection_id, turn)
      |> then(&emit_participant_transcription(connection_id, turn, signal.text, false, &1))
    else
      state
    end
  end

  defp complete_audio_turn(
         signal,
         connection_id,
         %{speech_to_text: %{turn: nil}},
         %{speech_to_speech_capability: %{activity_turn: %{suppressed?: true}}} = state,
         _
       ) do
    ActivityControl.finish_suppressed(state, connection_id, signal)
  end

  defp complete_audio_turn(signal, connection_id, connection, state, observation) do
    turn = connection.speech_to_text.turn

    if matching_active_turn?(turn, signal) and is_binary(signal.text) do
      observation = observe_completion(observation, turn)
      turn = %{turn | last_text: signal.text}

      state =
        state
        |> put_connection_turn(connection_id, turn)
        |> then(&emit_participant_transcription(connection_id, turn, signal.text, true, &1))
        |> emit_participant_audio_turn_completed(connection_id, turn)
        |> put_connection_turn(connection_id, nil)
        |> ActivityControl.finish(connection_id, signal)
        |> NativeInput.resume_caller(turn)

      dispatch_committed_audio_turn(
        connection_id,
        connection,
        turn,
        signal.text,
        state,
        observation
      )
    else
      state
    end
  end

  defp observe_completion(observation, turn),
    do: observe_turn(observation, turn, :room_turn_completed)

  defp observe_turn(%CaptureHandoff{} = handoff, turn, kind) do
    if is_reference(turn.allocation_generation) and is_reference(turn.turn_ref) do
      case CaptureHandoff.offer(
             handoff,
             {kind, turn.allocation_generation, turn.turn_ref, turn.id, turn.command_id,
              System.monotonic_time(:microsecond)}
           ) do
        :ok -> handoff
        _ -> nil
      end
    end
  end

  defp observe_turn(_observation, _turn, _kind), do: nil

  defp emit_participant_transcription(connection_id, turn, text, final, state) do
    connection = Map.fetch!(state.connections, connection_id)

    event = %ParticipantTranscription{
      id: Id.generate(:event),
      sequence: state.next_sequence,
      tenant_id: state.snapshot.tenant_id,
      room_id: state.snapshot.room_id,
      incarnation_id: state.snapshot.incarnation_id,
      participant_id: connection.participant_id,
      connection_id: connection_id,
      command_id: turn.command_id,
      correlation_id: turn.id,
      text: text,
      final: final,
      provider_turn_index: turn.provider_turn_index,
      occurred_at: DateTime.utc_now(:millisecond)
    }

    {state, source_policy, recipients} =
      EventPublisher.publish_transcript_with_recipients(state, connection.pid, event,
        media_policy_revision: turn.policy_revision,
        virtual_recipient_participant_id:
          CallerMessages.recipient(state, event) ||
            Vxpipe.CallEngine.RoomAuthority.NativeTrigger.recipient(state, event)
      )

    state =
      Vxpipe.CallEngine.RoomAuthority.NativeTrigger.capture(
        state,
        event,
        source_policy,
        recipients
      )

    state = CallerMessages.transcript(state, event, recipients)
    state = NativeInput.external_final(state, event, recipients)
    %{state | next_sequence: state.next_sequence + 1}
  end

  defp emit_participant_audio_turn_completed(state, connection_id, turn) do
    connection = Map.fetch!(state.connections, connection_id)

    event = %ParticipantTurnCompleted{
      id: Id.generate(:event),
      sequence: state.next_sequence,
      tenant_id: state.snapshot.tenant_id,
      room_id: state.snapshot.room_id,
      incarnation_id: state.snapshot.incarnation_id,
      participant_id: connection.participant_id,
      connection_id: connection_id,
      command_id: turn.command_id,
      correlation_id: turn.id,
      modality: :audio,
      occurred_at: DateTime.utc_now(:millisecond)
    }

    state = EventPublisher.publish(state, connection.pid, event)
    %{state | next_sequence: state.next_sequence + 1}
  end

  defp dispatch_committed_audio_turn(connection_id, connection, turn, text, state, observation) do
    content = String.trim(text)

    result =
      if content == "" or State.caller_input_held?(state, connection.participant_id) do
        :empty
      else
        SendText.new(
          id: turn.command_id,
          tenant_id: state.snapshot.tenant_id,
          actor_id: connection.actor_id,
          room_id: state.snapshot.room_id,
          incarnation_id: state.snapshot.incarnation_id,
          participant_id: connection.participant_id,
          connection_id: connection_id,
          correlation_id: turn.id,
          content: content,
          run_immediately: false,
          audio_response: true,
          deadline: DateTime.add(DateTime.utc_now(), 5, :second),
          tenant_timezone: state.snapshot.tenant_timezone
        )
      end

    case result do
      {:ok, command}
      when state.text_capability != nil and state.speech_to_speech_runtime == nil and
             state.speech_to_speech_capability == nil ->
        source_policy =
          transcript_source_policy(state, command.participant_id, turn.policy_revision)

        command = with_model_input(command, turn.agent_mode, source_policy, state)

        case AgentOutput.interrupt(command, state) do
          {:ok, state} ->
            case FirstMessage.respond(state.text_capability, command, state) do
              {:ok, state} ->
                archive_recorder =
                  ArchiveRecorder.accepted_input(
                    state.archive_recorder,
                    command,
                    :audio,
                    source_policy
                  )

                state
                |> Map.put(:archive_recorder, archive_recorder)
                |> CallerAnswer.accepted(command)
                |> TurnState.put(command, observation)

              {:error, reason} ->
                reject_audio_turn(state, connection, command, reason)
            end

          {:error, reason} ->
            reject_audio_turn(state, connection, command, reason)
        end

      _empty_or_invalid ->
        state
    end
  end

  # The room committed this audio turn, but the coordinator refused it.
  # Publish the failure immediately, while this connection still owns it.
  defp reject_audio_turn(state, connection, command, reason) do
    state = TurnState.put(state, command)
    state = AgentOutput.publish_turn_failed(command, reason, connection, state)
    CallerIdle.reconcile(state)
  end

  defp matching_active_turn?(nil, _signal), do: false

  defp matching_active_turn?(turn, signal) do
    turn.policy_revision == signal.policy_revision and
      turn.provider_turn_index == signal.provider_turn_index and
      turn.allocation_generation == signal.allocation_generation and
      turn.turn_ref == signal.turn_ref
  end

  defp new_policy_session?(nil, _signal), do: true

  defp new_policy_session?(turn, signal) do
    turn.policy_revision != signal.policy_revision or
      turn.allocation_generation != signal.allocation_generation or
      turn.turn_ref != signal.turn_ref
  end

  defp current_native_signal?(%Signal{kind: kind} = signal, connection, state)
       when kind in [:turn_started, :transcript_updated, :turn_ended] do
    if state.speech_to_speech_runtime == nil do
      true
    else
      with true <- is_reference(signal.allocation_generation),
           {:ok, %{allocation_generation: generation, audio_origin: origin}} <-
             SpeechToText.input_binding(connection.speech_to_text.capability),
           true <- generation == signal.allocation_generation do
        valid_activity_signal?(ActivityControl.mode(state), origin, signal)
      else
        _stale_or_unavailable -> false
      end
    end
  catch
    :exit, _reason -> false
  end

  defp current_native_signal?(_signal, _connection, _state), do: true

  defp valid_activity_signal?("provider", _origin, _signal), do: true

  defp valid_activity_signal?(mode, origin, signal) when mode in ["external", "hybrid"] do
    is_map(origin) and is_reference(signal.turn_ref) and
      signal.allocation_generation == origin.allocation_generation and
      signal.audio_input_interval == origin.audio_input_interval and
      signal.audio_output_interval == origin.audio_output_interval
  end

  defp valid_activity_signal?(_mode, _origin, _signal), do: false

  defp transcript_source_policy(_state, _participant_id, nil), do: %{}

  defp transcript_source_policy(state, participant_id, policy_revision) do
    EventPublisher.transcript_source_policy(state, participant_id, policy_revision)
  end

  defp put_connection_turn(state, connection_id, turn) do
    connection = Map.fetch!(state.connections, connection_id)
    speech_to_text = %{connection.speech_to_text | turn: turn}
    connection = %{connection | speech_to_text: speech_to_text}
    %{state | connections: Map.put(state.connections, connection_id, connection)}
  end

  defp emit_participant_text_turn(state, command) do
    connection = Map.fetch!(state.connections, command.connection_id)
    occurred_at = DateTime.utc_now(:millisecond)

    event_fields = %{
      tenant_id: state.snapshot.tenant_id,
      room_id: state.snapshot.room_id,
      incarnation_id: state.snapshot.incarnation_id,
      participant_id: command.participant_id,
      connection_id: command.connection_id,
      command_id: command.id,
      correlation_id: command.correlation_id,
      modality: :text,
      occurred_at: occurred_at
    }

    started =
      struct!(
        ParticipantTurnStarted,
        Map.merge(event_fields, %{id: Id.generate(:event), sequence: state.next_sequence})
      )

    completed =
      struct!(
        ParticipantTurnCompleted,
        Map.merge(event_fields, %{id: Id.generate(:event), sequence: state.next_sequence + 1})
      )

    state = EventPublisher.publish(state, connection.pid, started)

    archive_recorder =
      ArchiveRecorder.accepted_input(
        state.archive_recorder,
        command,
        :text,
        command.source_transcript_policy
      )

    state = %{state | archive_recorder: archive_recorder}
    state = EventPublisher.publish(state, connection.pid, completed)
    %{state | next_sequence: state.next_sequence + 2}
  end

  defp agent_busy(reason) do
    Error.new(
      :agent_busy,
      "The room agent cannot accept this turn right now.",
      retryable: true,
      details: %{"reason" => Atom.to_string(reason)}
    )
  end

  defp with_model_input(command, mode, source_policy, state) do
    {:ok, input} =
      Vxpipe.AgentRuntime.Input.participant(command.participant_id, command.content, mode)

    %{
      command
      | model_input: input,
        caller_observer: CallerMessages.observer(state, command),
        source_transcript_policy: source_policy,
        attachment: Map.fetch!(state.connections, command.connection_id).attachment
    }
  end
end
