defmodule Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.RetiringSpeechSource do
  @moduledoc false

  alias Vxpipe.CallEngine.Capability.SpeechToSpeech.{ToolCompletions, Tree}
  alias Vxpipe.CallEngine.MediaPolicy.Authority
  alias Vxpipe.CallEngine.Tool.{CompletionLease, PlatformResult}

  def retain(
        %{speech_to_speech_capability: %{pid: pid} = binding} = state,
        %{source_capability: pid} = request
      ) do
    :ok =
      Authority.retire_connection_enforcers(state.media_policy_authority, binding.connection, [
        pid,
        binding.ingress
      ])

    retiring = %{
      participant_id: request.source_participant_id,
      activation_id: request.source_activation_id,
      participant_supervisor:
        Map.fetch!(state.participant_supervisors, request.source_participant_id),
      speech_monitor: Process.monitor(pid),
      completion_bridge: Tree.tool_completions(pid),
      invocation_id: request.tool_call_id
    }

    %{state | pending_agent_teardowns: Map.put(state.pending_agent_teardowns, pid, retiring)}
  end

  def retain(state, _request), do: state

  def complete(
        state,
        bridge,
        %CompletionLease{
          invocation_id: id,
          completion: %{outcome: {:ok, %PlatformResult{effect: :participant_transfer_committed}}}
        } = lease
      ) do
    Enum.find_value(state.pending_agent_teardowns, :unhandled, fn
      {capability, %{completion_bridge: ^bridge, invocation_id: ^id, participant_id: participant}} ->
        case ToolCompletions.acknowledge(bridge, lease) do
          :ok -> {:ok, capability, participant}
          {:error, _reason} -> :unhandled
        end

      _other ->
        false
    end)
  end

  def complete(_state, _bridge, _lease), do: :unhandled
end
