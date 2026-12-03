defmodule Vxpipe.Providers.Sarvam.STTSocket do
  @moduledoc false
  @behaviour Vxpipe.CallEngine.Speech.Socket
  alias Vxpipe.CallEngine.Speech.Socket
  alias Vxpipe.Providers.Sarvam.STT

  def start_link(options) do
    Socket.start_link(Keyword.put(options, :connect_mode, :deferred), __MODULE__, %{
      owner: Keyword.fetch!(options, :owner)
    })
  end

  def send_audio(socket, audio) do
    with :ok <- STT.validate_audio(audio), do: send_chunks(socket, audio)
  end

  defp send_chunks(_socket, <<>>), do: :ok

  defp send_chunks(socket, audio) do
    size = min(byte_size(audio), 3200)
    <<chunk::binary-size(^size), rest::binary>> = audio
    frame = {:text, JSON.encode!(%{event: "audio_input", audio: Base.encode64(chunk)})}
    with :ok <- Socket.send_frame(socket, frame), do: send_chunks(socket, rest)
  end

  def start_turn(socket), do: Socket.send_frame(socket, {:text, ~s({"event":"speech_start"})})
  def end_turn(socket), do: Socket.send_frame(socket, {:text, ~s({"event":"speech_end"})})
  def finish_input(socket), do: Socket.send_frame(socket, {:text, ~s({"event":"end"})})

  @impl true
  def handle_frame({:text, payload}, state), do: notify(state, {:message, payload})
  def handle_frame(_invalid, state), do: notify(state, {:closed, :invalid_frame})

  @impl true
  def handle_disconnect(_reason, state), do: notify(state, {:closed, :connection_lost})

  @impl true
  def handle_peer_close(status, state), do: notify(state, {:peer_closed, status})

  defp notify(state, event) do
    send(state.owner, {:vxpipe_stt_transport, self(), event})
    {:ok, state}
  end
end
