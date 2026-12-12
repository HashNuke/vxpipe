defmodule Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.STSDestination do
  @moduledoc "Private preparation of the receiving agent's STS allocation during a handoff."

  alias Vxpipe.CallEngine.{ParticipantCapabilitySupervisor, STSInputHandle}
  alias Vxpipe.CallEngine.Capability.SpeechToSpeech.Tree
  alias Vxpipe.CallEngine.Capability.SpeechToText
  alias Vxpipe.CallEngine.MediaPolicy.Authority
  alias Vxpipe.CallEngine.RoomAuthority.{FirstMessage, SpeechToSpeech, STTAudioAdmission}
  alias Vxpipe.CallEngine.RoomAuthority.SpeechToSpeech.Allocation

  @derive {Inspect, only: [:participant_id, :connection_id, :ready?]}
  defstruct [
    :pid,
    :monitor,
    :connection,
    :connection_id,
    :input_handle,
    :ingress,
    :participant_id,
    :participant_supervisor,
    :runtime,
    :first_message,
    :scope,
    :mcp_owner,
    provider_ready?: false,
    tools_ready?: false,
    ready?: false
  ]

  def start(state, pending, preparation) do
    request = pending.request
    destination = preparation.destination
    participant = destination.participant

    first_message =
      FirstMessage.for_agent_activation(
        participant,
        request.caller_participant_id,
        preparation.first_activation?
      )

    with [{id, %{output_sink: sink} = connection}]
         when id == request.connection_id and is_pid(sink) <-
           Enum.filter(state.connections, fn {_id, connection} ->
             connection.role == :human and connection.admission == :main
           end),
         true <- connection.participant_id == request.caller_participant_id,
         # Entry's destination has no policy presence until commit.
         true <-
           request.source_flow_key == "__entry__" or
             activity_binding(connection, destination.speech_to_speech) == :ok,
         {:ok, policy} <- SpeechToSpeech.allocation_policy(state),
         {:ok, pid, runtime, _deadline, tools} <-
           Allocation.start(
             %{state | first_message: first_message},
             connection,
             destination.speech_to_speech,
             policy,
             deadline: pending.deadline_ms,
             participant_supervisor: preparation.participant.participant_supervisor,
             private_destination?: true
           ) do
      {:ok,
       %__MODULE__{
         pid: pid,
         participant_supervisor: preparation.participant.participant_supervisor,
         monitor: Process.monitor(pid),
         connection: connection.pid,
         connection_id: request.connection_id,
         input_handle: STSInputHandle.new(connection.attach_command, connection.pid),
         participant_id: participant.participant_id,
         runtime: runtime,
         first_message: first_message,
         scope: %{
           owner: pending.task.pid,
           attempt_id: pending.attempt_id,
           deadline_ms: pending.deadline_ms,
           participant_id: participant.participant_id,
           # The initial native allocation can be retired and replaced on a source cutover.
           retain_group?: request.source_flow_key == "__entry__"
         },
         mcp_owner: tools,
         tools_ready?: is_nil(tools)
       }}
    else
      _unavailable -> {:error, :destination_media_unavailable}
    end
  catch
    :exit, _reason -> {:error, :destination_media_unavailable}
  end

  defp activity_binding(connection, %{provider: {_module, options}, participant_id: agent}) do
    if Keyword.get(options, :turn_control, "provider") in ["external", "hybrid"] do
      with %{speech_to_text: %{capability: stt}} <- connection,
           {:ok, %{status: :ready, activity_origin: %{agent_id: ^agent}, identity: identity}} <-
             SpeechToText.input_binding(stt),
           true <- identity == Map.take(connection.attach_command, Map.keys(identity)) do
        :ok
      else
        _unready -> {:error, :destination_media_unavailable}
      end
    else
      :ok
    end
  end

  def signal(%{pid: pid, provider_ready?: false} = staged, {:vxpipe_sts_ready, pid}, state),
    do: prepare_input(%{staged | provider_ready?: true}, state)

  def signal(
        %{mcp_owner: owner, runtime: %{activation_id: activation}, tools_ready?: false} = staged,
        {:vxpipe_remote_tools_ready, owner, activation},
        state
      )
      when is_pid(owner) do
    if Tree.remote_mcp_owner(staged.pid) == owner,
      do: prepare_input(%{staged | tools_ready?: true}, state),
      else: {:error, :destination_media_unavailable}
  end

  def signal(%{pid: pid}, {:vxpipe_sts_unavailable, pid, _reason}, _state),
    do: {:error, :destination_media_unavailable}

  def signal(%{monitor: ref, pid: pid}, {:DOWN, ref, :process, pid, _reason}, _state),
    do: {:error, :destination_media_unavailable}

  def signal(_staged, _message, _state), do: :unmatched

  defp prepare_input(%{provider_ready?: true, tools_ready?: true} = staged, state) do
    with {:ok, ingress} <- Allocation.start_input(staged.pid, staged),
         {:ok, _base_snapshot} <-
           Authority.register_private_enforcers(
             state.media_policy_authority,
             [staged.pid, ingress],
             staged.connection,
             staged.scope
           ) do
      {:ok, %{staged | ingress: ingress, ready?: true}}
    else
      _unavailable -> {:error, :destination_media_unavailable}
    end
  catch
    :exit, _reason -> {:error, :destination_media_unavailable}
  end

  defp prepare_input(staged, _state), do: {:ok, staged}

  def activate(state, %{ready?: true} = staged) do
    with {:ok, snapshot} <- current_connection_policy(state, staged),
         :ok <- STSInputHandle.select(staged.input_handle, staged.ingress) do
      Process.demonitor(staged.monitor, [:flush])

      state =
        SpeechToSpeech.bind_capability(
          state,
          staged.pid,
          staged.participant_id,
          staged.runtime.activation_id
        )

      binding =
        Map.merge(state.speech_to_speech_capability, %{
          connection_id: staged.connection_id,
          connection: staged.connection,
          ingress: staged.ingress,
          input_handle: staged.input_handle,
          provider_ready?: true,
          tools_ready?: true,
          mcp_owner: staged.mcp_owner
        })

      state = %{
        state
        | speech_to_speech_capability: binding,
          speech_to_speech_runtime: staged.runtime,
          speech_to_speech_ready?: true,
          speech_to_speech_recovery: nil,
          speech_to_speech_policy_revision: snapshot.revision,
          first_message: staged.first_message
      }

      case Map.fetch!(state.connections, staged.connection_id).speech_to_text do
        %{ingress: ingress} ->
          STTAudioAdmission.enable_source_cutover(state, staged.connection_id, ingress)

        nil ->
          :ok
      end

      _ = STTAudioAdmission.synchronize(state, staged.connection_id)
      {:ok, state}
    end
  catch
    :exit, _reason -> {:error, :destination_media_unavailable}
  end

  def activate(_state, _staged), do: {:error, :destination_media_unavailable}

  defp current_connection_policy(state, staged) do
    with %{pid: pid} = connection when pid == staged.connection <-
           Map.get(state.connections, staged.connection_id),
         :ok <- activity_binding(connection, staged.runtime),
         snapshot = Authority.snapshot(state.media_policy_authority),
         true <- MapSet.member?(snapshot.present_participant_ids, staged.participant_id),
         do: {:ok, snapshot},
         else: (_stale -> {:error, :destination_media_unavailable})
  end

  def discard(state, staged) do
    Process.demonitor(staged.monitor, [:flush])

    if staged.ingress do
      Authority.retire_connection_enforcers(state.media_policy_authority, staged.connection, [
        staged.pid,
        staged.ingress
      ])
    end

    ParticipantCapabilitySupervisor.stop_speech_to_speech(staged.pid)

    :ok
  end
end
