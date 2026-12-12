defmodule Vxpipe.CallEngine.ParticipantCapabilitySupervisor do
  @moduledoc false

  use DynamicSupervisor

  alias Vxpipe.CallEngine.Capability.TextToSpeech.Tree, as: TextToSpeechTree
  alias Vxpipe.CallEngine.Command.AttachConnection
  alias Vxpipe.CallEngine.Capability.SpeechToText.ConnectionTree
  alias Vxpipe.CallEngine.Capability.SpeechToSpeech.Tree, as: SpeechToSpeechTree
  alias Vxpipe.CallEngine.Speech.PrivateInit
  alias Vxpipe.CallEngine.{ParticipantSupervisor, ProcessNames}

  def start_link(participant) do
    DynamicSupervisor.start_link(__MODULE__, :ok,
      name: ParticipantSupervisor.capabilities(participant)
    )
  end

  @impl true
  def init(:ok), do: DynamicSupervisor.init(strategy: :one_for_one)

  def start_child(participant, child) do
    case lookup(participant) do
      nil ->
        {:error, :participant_unavailable}

      supervisor ->
        DynamicSupervisor.start_child(
          supervisor,
          Supervisor.child_spec(child, restart: :temporary)
        )
    end
  catch
    :exit, _ -> {:error, :participant_unavailable}
  end

  def stop_child(participant, child) do
    case lookup(participant) do
      nil ->
        :ok

      supervisor ->
        case DynamicSupervisor.terminate_child(supervisor, child) do
          {:error, :not_found} -> :ok
          result -> result
        end
    end
  catch
    :exit, _ -> :ok
  end

  defp lookup(nil), do: nil
  defp lookup(participant), do: GenServer.whereis(ParticipantSupervisor.capabilities(participant))

  def start_text_to_speech(
        participant,
        incarnation_id,
        room_authority,
        participant_id,
        provider,
        provider_private,
        maximum_requests,
        usage \\ nil,
        room_format \\ nil
      )

  def start_text_to_speech(nil, _, _, _, _, _, _, _, _), do: {:error, :participant_unavailable}

  def start_text_to_speech(
        participant,
        incarnation_id,
        room_authority,
        participant_id,
        provider,
        provider_private,
        maximum_requests,
        usage,
        room_format
      ) do
    with {:ok, private_init} <- PrivateInit.open(provider_private, 5_000) do
      options = [
        owner: room_authority,
        participant_id: participant_id,
        provider: provider,
        provider_private: private_init,
        room_format:
          room_format || Vxpipe.CallEngine.Media.RoomFormat.for_incarnation(incarnation_id),
        maximum_requests: maximum_requests,
        name: speech_name(participant, participant_id, :tts),
        usage: usage
      ]

      result =
        try do
          start_child(participant, {TextToSpeechTree, options})
        after
          PrivateInit.close(private_init)
        end

      case result do
        {:ok, tree} -> {:ok, TextToSpeechTree.capability(tree)}
        {:error, _reason} = error -> error
      end
    end
  end

  @doc """
  Stops the temporary tree that owns `capability`. A capability without a
  parent record is already gone, so nothing else under the owner is touched.
  """
  def stop_text_to_speech(capability), do: stop_tree(TextToSpeechTree.parent(capability))

  def start_speech_to_text(
        participant,
        room_authority,
        %AttachConnection{} = command,
        provider,
        media_ingress_options,
        usage \\ nil,
        initialization_options \\ []
      ) do
    identity = [
      tenant_id: command.tenant_id,
      room_id: command.room_id,
      incarnation_id: command.incarnation_id,
      participant_id: command.participant_id,
      connection_id: command.connection_id
    ]

    private = Keyword.get(initialization_options, :provider_private, [])
    expires_in = max(DateTime.diff(command.deadline, DateTime.utc_now(), :millisecond), 1)

    with {:ok, private_init} <- PrivateInit.open(private, expires_in) do
      capability_options =
        identity ++
          [
            owner: room_authority,
            provider: provider,
            provider_private: private_init,
            usage: usage
          ] ++
          Keyword.take(initialization_options, [:initial_policy, :preparation, :activity_agent_id])

      tree_options = [
        owner: room_authority,
        incarnation_id: command.incarnation_id,
        connection_id: command.connection_id,
        capability_options: capability_options,
        ingress_options: identity ++ [origin_notifier: room_authority] ++ media_ingress_options
      ]

      result =
        try do
          start_child(participant, {ConnectionTree, tree_options})
        after
          PrivateInit.close(private_init)
        end

      case result do
        {:ok, tree} ->
          ConnectionTree.children(tree)

        {:error, _reason} = error ->
          error
      end
    end
  end

  def stop_speech_to_text(capability), do: stop_tree(ConnectionTree.parent(capability))

  def start_speech_to_speech(nil, _incarnation_id, options) when is_list(options),
    do: {:error, :participant_unavailable}

  def start_speech_to_speech(participant, incarnation_id, options) when is_list(options) do
    owner = Keyword.fetch!(options, :owner)
    agent_id = Keyword.fetch!(options, :agent_id)
    provider = Keyword.fetch!(options, :provider)
    provider_private = Keyword.get(options, :provider_private, [])

    with {:ok, private_init} <- PrivateInit.open(provider_private, 5_000) do
      tree_options =
        [
          owner: owner,
          agent_id: agent_id,
          provider: provider,
          provider_private: private_init,
          incarnation_id: incarnation_id,
          name: speech_name(participant, agent_id, :sts)
        ] ++
          Keyword.take(options, [
            :activation_id,
            :remote_mcp,
            :guardrails,
            :tool_invocation_options,
            :mcp_initialization_deadline,
            :human_id,
            :input_required?,
            :private_destination?,
            :opening_pending?,
            :sink,
            :policy,
            :policy_revision,
            :caller_source,
            :frame_identity,
            :usage_context,
            :output_generation
          ])

      result =
        try do
          start_child(participant, {SpeechToSpeechTree, tree_options})
        after
          PrivateInit.close(private_init)
        end

      case result do
        {:ok, tree} -> {:ok, SpeechToSpeechTree.capability(tree)}
        {:error, _reason} = error -> error
      end
    end
  end

  def stop_speech_to_speech(capability), do: stop_tree(SpeechToSpeechTree.parent(capability))

  # Temporary children are removed by their supervisor on EXIT and never restarted.
  defp stop_tree(nil), do: :ok

  defp stop_tree(tree) do
    Supervisor.stop(tree, :shutdown)
  catch
    :exit, :noproc -> :ok
    :exit, {:noproc, _call} -> :ok
  end

  def whereis_text_to_speech(tenant_id, room_id, participant_id),
    do: ProcessNames.whereis({:speech, tenant_id, room_id, participant_id, :tts})

  def whereis_speech_to_speech(tenant_id, room_id, agent_id),
    do: ProcessNames.whereis({:speech, tenant_id, room_id, agent_id, :sts})

  def whereis_speech_to_text(tenant_id, room_id, participant_id, connection_id),
    do: ProcessNames.whereis({:speech, tenant_id, room_id, participant_id, :stt, connection_id})

  defp speech_name(participant, participant_id, kind) do
    {tenant_id, room_id} = ParticipantSupervisor.scope(participant)
    ProcessNames.name({:speech, tenant_id, room_id, participant_id, kind})
  end
end
