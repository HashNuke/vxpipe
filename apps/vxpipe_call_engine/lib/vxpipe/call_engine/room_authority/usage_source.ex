defmodule Vxpipe.CallEngine.RoomAuthority.UsageSource do
  @moduledoc false

  alias Vxpipe.CallEngine.Archive.Recorder
  alias Vxpipe.CallEngine.Capability.SpeechToSpeech.Tree
  alias Vxpipe.CallEngine.RoomAuthority.{State, TextCapability}

  alias Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.{
    HumanPreparation,
    Pending,
    Preparation
  }

  @type source :: %{participant_id: String.t(), activation_id: String.t() | nil}

  @spec resolve_entry(State.t(), pid(), String.t(), pid()) ::
          {:ok, source()} | {:error, :unauthorized}
  def resolve_entry(
        %State{
          entry_run: %{
            binding: {%{participant_id: id}, activation, run},
            playback: %{capability: %{pid: voice}}
          }
        },
        run,
        activation,
        voice
      )
      when is_pid(run) and is_binary(activation) and is_pid(voice),
      do: {:ok, %{participant_id: id, activation_id: activation}}

  def resolve_entry(_state, _run_pid, _activation_id, _capability_pid),
    do: {:error, :unauthorized}

  @spec resolve(State.t(), pid()) :: {:ok, source()} | {:error, :unauthorized}
  def resolve(%State{} = state, capability) when is_pid(capability) do
    with :error <- active_text_source(state, capability),
         :error <- retiring_agent_source(state, capability),
         :error <- connection_speech_source(state, capability),
         :error <- active_speech_source(state, capability),
         :error <- pending_speech_source(state.pending_participant_transfer, capability) do
      {:error, :unauthorized}
    end
  end

  defp active_text_source(state, capability) do
    if TextCapability.current?(state, capability) do
      source(state.text_capability)
    else
      :error
    end
  end

  defp retiring_agent_source(state, capability) do
    case Map.fetch(state.pending_agent_teardowns, capability) do
      {:ok, %{activation_id: _activation} = pending} ->
        source(pending)

      {:ok, pending} ->
        activation_id =
          Recorder.participant_activation(state.archive_recorder, pending.participant_id)

        {:ok, %{activation_id: activation_id, participant_id: pending.participant_id}}

      :error ->
        Enum.find_value(state.pending_agent_teardowns, :error, fn
          {_pid, %{completion_bridge: ^capability} = pending} -> source(pending)
          _other -> false
        end)
    end
  end

  defp connection_speech_source(state, capability) do
    Enum.find_value(state.connections, :error, fn {_connection_id, connection} ->
      case Map.get(connection, :speech_to_text) do
        %{capability: ^capability} ->
          activation_id =
            Recorder.participant_activation(state.archive_recorder, connection.participant_id)

          {:ok,
           %{
             activation_id: activation_id,
             participant_id: connection.participant_id
           }}

        _unbound ->
          false
      end
    end)
  end

  defp active_speech_source(%{text_to_speech_capability: nil} = state, capability) do
    active_sts_source(state, capability)
  end

  defp active_speech_source(state, capability) do
    case speech_source(state.text_to_speech_capability, capability) do
      {:ok, _source} = ok -> ok
      :error -> active_sts_source(state, capability)
    end
  end

  defp active_sts_source(%{speech_to_speech_capability: nil}, _capability), do: :error

  defp active_sts_source(state, capability) do
    binding = state.speech_to_speech_capability

    if capability == Tree.tool_completions(binding.pid),
      do: source(binding),
      else: speech_source(binding, capability)
  end

  defp pending_speech_source(
         %Pending{preparation: %HumanPreparation{text_to_speech: text_to_speech}},
         capability
       ) do
    speech_source(text_to_speech, capability)
  end

  defp pending_speech_source(
         %Pending{preparation: %Preparation{speech_to_speech: %{pid: pid, runtime: runtime}}},
         pid
       ),
       do: source(runtime)

  defp pending_speech_source(
         %Pending{preparation: %Preparation{text_to_speech: text_to_speech}},
         capability
       ) do
    speech_source(text_to_speech, capability)
  end

  defp pending_speech_source(_pending, _capability), do: :error

  defp speech_source(nil, _capability), do: :error

  defp speech_source(%{pid: capability} = text_to_speech, capability) do
    source(text_to_speech)
  end

  defp speech_source(_text_to_speech, _capability), do: :error

  defp source(capability) do
    {:ok,
     %{
       activation_id: Map.get(capability, :activation_id),
       participant_id: capability.participant_id
     }}
  end
end
