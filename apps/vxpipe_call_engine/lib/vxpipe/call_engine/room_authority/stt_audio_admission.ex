defmodule Vxpipe.CallEngine.RoomAuthority.STTAudioAdmission do
  @moduledoc "Room-owned binding of the selected source recognizer's current audio origin."

  alias Vxpipe.CallEngine.Capability.SpeechToText
  alias Vxpipe.CallEngine.Media.Ingress
  alias Vxpipe.CallEngine.RoomAuthority.State

  @spec enable_source_cutover(State.t(), String.t(), pid()) :: :ok | {:error, :unavailable}
  def enable_source_cutover(%State{speech_to_speech_runtime: nil}, _id, _ingress), do: :ok

  def enable_source_cutover(%State{} = state, connection_id, ingress)
      when is_binary(connection_id) and is_pid(ingress) do
    case selected_source(state, connection_id) do
      {:ok, %{source_control?: true}, _agent} -> Ingress.enable_source_cutover(ingress)
      _not_selected -> :ok
    end
  end

  def open_connection_input(%{admission: :main, speech_to_text: %{ingress: ingress}}) do
    _ = Ingress.open(ingress)
    :ok
  end

  def open_connection_input(_connection), do: :ok

  @spec synchronize(State.t(), String.t()) :: :ok | {:error, term()}
  def synchronize(%State{} = state, connection_id) do
    case selected_source(state, connection_id) do
      {:ok, %{speech_to_text: %{capability: capability, ingress: ingress}} = connection, agent} ->
        bind_current(state, connection_id, connection, capability, ingress, agent)

      _not_selected ->
        :ok
    end
  end

  defp selected_source(
         %State{participant_transfer_runtime: %{plan: plan}} = state,
         connection_id
       ) do
    with agent when is_binary(agent) <- selected_agent(state, plan),
         {:ok, caller} <- Map.fetch(plan.participants, plan.entry_caller),
         %{role: :human, admission: :main, participant_id: source} = connection <-
           Map.get(state.connections, connection_id),
         true <- source == caller.participant_id do
      {:ok, connection, agent}
    else
      _not_selected -> :error
    end
  end

  defp selected_source(_state, _connection_id), do: :error

  defp selected_agent(%{speech_to_speech_runtime: %{participant_id: agent}}, _plan), do: agent

  # Caller STT prepares before Entry's destination has a running STS allocation.
  defp selected_agent(%{entry_run: entry}, plan) when not is_nil(entry) do
    receiver = Map.fetch!(plan.participants, plan.entry_receiver)
    if receiver.capabilities.speech_to_speech, do: receiver.participant_id
  end

  defp selected_agent(_state, _plan), do: nil

  defp bind_current(state, connection_id, connection, capability, ingress, agent) do
    expected_identity = %{
      tenant_id: state.snapshot.tenant_id,
      room_id: state.snapshot.room_id,
      incarnation_id: state.snapshot.incarnation_id,
      participant_id: connection.participant_id,
      connection_id: connection_id
    }

    binding =
      case SpeechToText.input_binding(capability) do
        {:ok,
         %{
           identity: ^expected_identity,
           allocation_generation: generation,
           resource: %{policy_interval: interval},
           audio_origin: origin
         }} ->
          {:ok, generation, interval, origin}

        _unready_or_changed ->
          {:error, :source_origin_unavailable}
      end

    with {:ok, generation, interval, origin} <- binding,
         :ok <- Ingress.bind_native_generation(ingress, generation, interval) do
      origin = if is_map(origin) and Map.get(origin, :agent_id) == agent, do: origin
      Ingress.bind_audio_origin(ingress, origin)
    end
  end
end
