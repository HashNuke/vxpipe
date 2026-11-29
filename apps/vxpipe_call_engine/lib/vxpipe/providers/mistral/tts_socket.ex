defmodule Vxpipe.Providers.Mistral.TTSSocket do
  @moduledoc false
  @behaviour Vxpipe.CallEngine.Speech.Socket
  alias Vxpipe.CallEngine.Speech.Socket
  alias Vxpipe.Providers.Mistral.WaveStream

  def start_link(options) do
    voice = Keyword.fetch!(options, :connection).voice
    settings = %{"voice" => voice, "response_format" => "wav", "streaming_mode" => "responsive"}

    Socket.start_link(Keyword.put(options, :connect_mode, :deferred), __MODULE__, %{
      owner: Keyword.fetch!(options, :owner),
      settings: settings,
      phase: :created,
      context: nil,
      wave: nil
    })
  end

  def send_control(socket, {:append, context, payload}),
    do: Socket.send_frame(socket, {:text, payload}, context)

  def send_control(socket, payload), do: Socket.send_frame(socket, {:text, payload})
  def close(socket, goodbye), do: Socket.close(socket, goodbye)

  @impl true
  def handle_sent(context, state), do: %{state | context: context, wave: %WaveStream{}}

  @impl true
  def handle_frame({:text, payload}, state) when byte_size(payload) <= 1_400_000 do
    case JSON.decode(payload) do
      {:ok, message} -> receive_event(state, message)
      _ -> fail(state)
    end
  end

  def handle_frame(_, state), do: fail(state)

  defp receive_event(%{phase: :created} = state, %{
         "type" => "session.created",
         "session" => session
       })
       when is_map(session) do
    notify(
      %{state | phase: :updated},
      {:configure, JSON.encode!(%{type: "session.update", session: state.settings})}
    )
  end

  defp receive_event(%{phase: :updated} = state, %{
         "type" => "session.updated",
         "session" => settings
       })
       when is_map(settings) do
    if Map.take(settings, Map.keys(state.settings)) == state.settings,
      do: notify(%{state | phase: :ready}, {:control, :ready}),
      else: fail(state)
  end

  defp receive_event(%{context: context} = state, %{
         "type" => "speech.audio.delta",
         "audio_data" => data
       })
       when is_binary(context) and is_binary(data) do
    with {:ok, bytes} <- Base.decode64(data),
         {:ok, wave, pcm} <- WaveStream.push(state.wave, bytes) do
      forward(%{state | wave: wave}, pcm)
    else
      _ -> fail(state)
    end
  end

  defp receive_event(%{context: context} = state, %{"type" => "speech.audio.done"})
       when is_binary(context) do
    if WaveStream.complete?(state.wave),
      do: notify(%{state | context: nil, wave: nil}, {:control, {:final, context}}),
      else: fail(state)
  end

  defp receive_event(state, _), do: fail(state)

  defp forward(state, ""), do: {:ok, state}

  defp forward(state, pcm) do
    ref = make_ref()
    send(state.owner, {:vxpipe_tts_transport, self(), {:audio, ref, {state.context, pcm}}})
    {:await, ref, state}
  end

  @impl true
  def handle_disconnect(_, state), do: fail(state)
  @impl true
  def handle_peer_close(_, state), do: fail(state)
  defp fail(state), do: notify(state, {:control, {:error, :provider_failure}})

  defp notify(state, message) do
    send(state.owner, {:vxpipe_tts_transport, self(), message})
    {:ok, state}
  end
end
