defmodule Vxpipe.Providers.FishAudio.STTSocket do
  @moduledoc false
  @behaviour Vxpipe.CallEngine.Speech.Socket
  alias Vxpipe.CallEngine.Speech.Socket
  alias Vxpipe.Providers.FishAudio.{Protocol, STT}

  def start_link(options) do
    Socket.start_link(Keyword.put(options, :connect_mode, :deferred), __MODULE__, %{
      keepalive_interval: 15_000,
      owner: Keyword.fetch!(options, :owner)
    })
  end

  def send_audio(socket, audio) do
    with :ok <- STT.validate_audio(audio), do: Socket.send_frame(socket, Protocol.audio(audio))
  end

  def configure(socket),
    do:
      Socket.send_frame(
        socket,
        Protocol.frame(%{
          type: "config",
          audio: %{format: "pcm_s16le", sample_rate: 16_000, channels: 1},
          turn_detection: %{mode: "vad"},
          results: %{drafts: true, diarize: false, tag_audio_events: false}
        })
      )

  def finish_input(socket), do: Socket.send_frame(socket, Protocol.frame(%{type: "audio_done"}))
  def finalize(socket), do: Socket.send_frame(socket, Protocol.frame(%{type: "finalize"}))

  @impl true
  def handle_frame(frame, state) do
    case Protocol.decode(frame) do
      {:ok, message} -> notify(state, {:message, message})
      _ -> notify(state, {:closed, :invalid_frame})
    end
  end

  @impl true
  def handle_disconnect(_reason, state), do: notify(state, {:closed, :connection_lost})

  @impl true
  def handle_peer_close(status, state), do: notify(state, {:peer_closed, status})

  defp notify(state, event) do
    send(state.owner, {:vxpipe_stt_transport, self(), event})
    {:ok, state}
  end
end
