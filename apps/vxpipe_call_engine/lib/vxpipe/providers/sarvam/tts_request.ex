defmodule Vxpipe.Providers.Sarvam.TTSRequest do
  @moduledoc "Owns the WebSocket for one credited utterance."
  alias Vxpipe.CallEngine.Speech.SocketConnection
  alias Vxpipe.Providers.Sarvam.TTS

  def run(config, text, consume) do
    with {:ok, socket, frames} <- SocketConnection.open(TTS.connection_options(config), []) do
      try do
        with {:ok, socket} <- write(socket, TTS.frames(config, text)) do
          read(socket, frames, consume)
        end
      after
        SocketConnection.close(socket)
      end
    end
  end

  defp write(socket, []), do: {:ok, socket}

  defp write(socket, [frame | rest]) do
    with {:ok, socket} <- SocketConnection.send_frame(socket, {:text, JSON.encode!(frame)}),
         do: write(socket, rest)
  end

  defp read(socket, [], consume) do
    receive do
      message ->
        with {:ok, socket, frames} <- SocketConnection.receive_frames(socket, message),
             do: read(socket, frames, consume)
    after
      15_000 -> {:error, :provider_timeout}
    end
  end

  defp read(socket, [{:text, payload} | rest], consume) when byte_size(payload) <= 1_500_000 do
    case JSON.decode(payload) do
      {:ok, %{"type" => "audio", "data" => %{"audio" => encoded, "content_type" => "audio/pcm"}}}
      when is_binary(encoded) ->
        with {:ok, audio} when byte_size(audio) > 0 and rem(byte_size(audio), 2) == 0 <-
               Base.decode64(encoded),
             :ok <- deliver(audio, consume),
             do: read(socket, rest, consume)

      {:ok, %{"type" => "event", "data" => %{"event_type" => "final"}}} ->
        :ok

      _ ->
        {:error, :provider_failure}
    end
  end

  defp read(socket, [{:ping, data} | rest], consume) do
    with {:ok, socket} <- SocketConnection.send_frame(socket, {:pong, data}),
         do: read(socket, rest, consume)
  end

  defp read(_, _, _), do: {:error, :incomplete_stream}

  defp deliver(<<>>, _consume), do: :ok

  defp deliver(audio, consume) do
    size = min(byte_size(audio), 65_536)
    <<chunk::binary-size(^size), rest::binary>> = audio
    with :ok <- consume.(chunk), do: deliver(rest, consume)
  end
end
