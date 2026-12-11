defmodule Vxpipe.CallEngine.Entry.CapabilitySupervisor do
  @moduledoc false

  use DynamicSupervisor

  alias Vxpipe.CallEngine.Capability.TextToSpeech.Tree, as: TextToSpeechTree
  alias Vxpipe.CallEngine.Media.RoomFormat
  alias Vxpipe.CallEngine.Speech.PrivateInit
  alias Vxpipe.CallEngine.TextToSpeechRuntime

  alias Vxpipe.CallEngine.OpeningAudio.{
    Asset,
    CachedPlaybackRequest,
    FilePlaybackRequest,
    Player,
    Settings,
    TextCacheSink
  }

  def start_link(options) do
    activation_id = Keyword.fetch!(options, :activation_id)
    DynamicSupervisor.start_link(__MODULE__, :ok, name: via(activation_id))
  end

  def child_spec(options) do
    activation_id = Keyword.fetch!(options, :activation_id)

    %{
      id: {__MODULE__, activation_id},
      start: {__MODULE__, :start_link, [options]},
      type: :supervisor
    }
  end

  @impl true
  def init(:ok), do: DynamicSupervisor.init(strategy: :one_for_one)

  def whereis(activation_id) when is_binary(activation_id) do
    GenServer.whereis(via(activation_id))
  end

  def start_text_to_speech(
        activation_id,
        owner,
        %TextToSpeechRuntime{} = runtime,
        incarnation_id
      )
      when is_binary(activation_id) and is_pid(owner) and is_binary(incarnation_id) do
    with {:ok, private_init} <- PrivateInit.open(runtime.provider_private, 5_000) do
      options = [
        owner: owner,
        participant_id: runtime.participant_id,
        provider: runtime.provider,
        provider_private: private_init,
        room_format: RoomFormat.for_incarnation(incarnation_id),
        maximum_requests: runtime.maximum_requests,
        name: entry_text_to_speech_ref(activation_id),
        usage: text_to_speech_usage(runtime)
      ]

      result =
        try do
          DynamicSupervisor.start_child(via(activation_id), {TextToSpeechTree, options})
        after
          PrivateInit.close(private_init)
        end

      case result do
        {:ok, tree} -> {:ok, TextToSpeechTree.capability(tree)}
        {:error, _reason} = error -> error
      end
    end
  end

  def start_opening_audio_gate(activation_id, options)
      when is_binary(activation_id) and is_list(options) do
    DynamicSupervisor.start_child(
      via(activation_id),
      {Vxpipe.CallEngine.OpeningAudio.PlaybackGate, options}
    )
  end

  def start_opening_audio(
        activation_id,
        owner,
        %FilePlaybackRequest{} = request,
        %Settings{} = settings
      )
      when is_binary(activation_id) and is_pid(owner) do
    options = [
      owner: owner,
      incarnation_id: request.incarnation_id,
      request: request,
      settings: settings
    ]

    DynamicSupervisor.start_child(via(activation_id), {Player, options})
  end

  def start_cached_opening_audio(
        activation_id,
        owner,
        %CachedPlaybackRequest{} = request,
        %Asset{} = asset
      )
      when is_binary(activation_id) and is_pid(owner) do
    options = [
      owner: owner,
      request: request,
      asset: asset,
      room_format: RoomFormat.for_incarnation(request.incarnation_id)
    ]

    DynamicSupervisor.start_child(via(activation_id), {Player, options})
  end

  def start_opening_audio_cache_sink(activation_id, options)
      when is_binary(activation_id) and is_list(options) do
    DynamicSupervisor.start_child(via(activation_id), {TextCacheSink, options})
  end

  def stop_worker(activation, worker) do
    DynamicSupervisor.terminate_child(via(activation), worker)
  catch
    :exit, _unavailable -> :ok
  end

  defp via(activation_id) do
    {:via, Registry,
     {Vxpipe.CallEngine.RoomRegistry, {:entry_capability_supervisor, activation_id}}}
  end

  defp entry_text_to_speech_ref(activation_id) do
    {:via, Registry, {Vxpipe.CallEngine.RoomRegistry, {:entry_text_to_speech, activation_id}}}
  end

  defp text_to_speech_usage(%TextToSpeechRuntime{} = runtime) do
    [
      call_id: runtime.call_id,
      activation_id: runtime.activation_id,
      provider: runtime.usage_provider
    ]
  end
end
