defmodule Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.Committer do
  @moduledoc false

  alias Vxpipe.CallEngine.AgentActivationSupervisor
  alias Vxpipe.CallEngine.AgentRuntime.Coordinator, as: AgentRuntimeCoordinator

  alias Vxpipe.CallEngine.RoomAuthority.{
    FirstMessage,
    SpeechToSpeech,
    Startup,
    State
  }

  alias Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.{
    Completion,
    Pending
  }

  def finish_ready(%Pending{} = pending, %State{} = state) do
    preparation = pending.preparation

    {:ok, result, state} =
      commit_available(pending.request, preparation, preparation.participant.snapshot, state)

    state = SpeechToSpeech.release(%{state | held_participant_ids: MapSet.new()})

    if preparation.speech_to_speech && state.source_cutover do
      pending = %{pending | handoff: Map.put(pending.handoff, :awaiting_input?, true)}
      %{state | pending_participant_transfer: pending}
    else
      finish(pending, result, state)
    end
  end

  def resume(
        %State{
          source_cutover: nil,
          pending_participant_transfer:
            %Pending{handoff: %{awaiting_input?: true} = handoff} = pending
        } = state
      )
      when not is_map_key(handoff, :failure) do
    finish(pending, Completion.result(pending.request), state)
  end

  def resume(state), do: state

  defp finish(%{preparation: %{speech_to_speech: %{pid: pid}}} = pending, result, state) do
    case state.speech_to_speech_capability do
      %{pid: ^pid, input_epoch: epoch} when is_reference(epoch) ->
        Completion.finish(pending, result, %{state | pending_participant_transfer: nil})

      _unavailable ->
        exit(Pending.failure_reason(pending, state, :handoff_release_failed))
    end
  end

  defp finish(pending, result, state), do: Completion.finish(pending, result, state)

  defp commit_available(request, preparation, destination_snapshot, state) do
    source_text_to_speech = state.text_to_speech_capability
    source_supervisor = Map.fetch!(state.participant_supervisors, request.source_participant_id)

    pending_agent_teardowns =
      Map.put_new(state.pending_agent_teardowns, request.source_capability, %{
        participant_id: request.source_participant_id,
        participant_supervisor: source_supervisor
      })

    state = Vxpipe.CallEngine.RoomAuthority.TurnState.clear(state)

    state = %{
      state
      | first_message:
          FirstMessage.for_agent_activation(
            preparation.destination.participant,
            request.caller_participant_id,
            preparation.first_activation?
          ),
        pending_agent_teardowns: pending_agent_teardowns,
        pending_participant_transfer: nil,
        text_capability: text_capability(preparation, destination_snapshot),
        text_capability_required?: not is_nil(preparation.destination.agent_activation),
        text_to_speech_capability: preparation.text_to_speech,
        text_to_speech_runtime: preparation.destination.text_to_speech
    }

    _ = Startup.discard_text_to_speech(source_text_to_speech, state)

    result = Completion.result(request)

    {:ok, result, state}
  end

  defp text_capability(%{destination: %{agent_activation: nil}}, _snapshot), do: nil

  defp text_capability(preparation, destination_snapshot) do
    %{
      activation_id: preparation.destination.participant.activation_id,
      module: AgentRuntimeCoordinator,
      monitor: nil,
      participant_id: destination_snapshot.participant_id,
      pid:
        AgentActivationSupervisor.child_ref(
          preparation.destination.participant.activation_id,
          :coordinator
        )
    }
  end
end
