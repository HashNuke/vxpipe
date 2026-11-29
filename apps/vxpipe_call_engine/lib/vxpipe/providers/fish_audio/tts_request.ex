defmodule Vxpipe.Providers.FishAudio.TTSRequest do
  @moduledoc false
  alias Vxpipe.CallEngine.Speech.SocketConnection
  alias Vxpipe.Providers.FishAudio.{Protocol, TTS}

  # The supervised utterance task owns the TCP socket, so cancellation closes
  # this generation even while the consumer is waiting for playback credit.
  def run(config, text, consume) do
    connection = %{
      url: config.endpoint,
      headers: [{"authorization", "Bearer " <> config.api_key}, {"model", config.model}]
    }

    with {:ok, socket, pending} <- SocketConnection.open(connection, receive_timeout: 10_000) do
      try do
        with {:ok, socket} <- submit(socket, TTS.messages(config, text)) do
          timer = Process.send_after(self(), :finish_text, 1_000)
          stream(socket, pending, consume, timer)
        end
      after
        SocketConnection.close(socket)
      end
    end
  end

  defp submit(socket, []), do: {:ok, socket}

  defp submit(socket, [message | rest]) do
    with {:ok, socket} <- SocketConnection.send_frame(socket, Protocol.frame(message)),
         do: submit(socket, rest)
  end

  defp stream(socket, [], consume, timer) do
    receive do
      :finish_text ->
        with {:ok, socket} <- stop_text(socket, timer), do: stream(socket, [], consume, nil)

      message ->
        with {:ok, socket, frames} <- SocketConnection.receive_frames(socket, message),
             do: stream(socket, frames, consume, timer)
    after
      30_000 -> {:error, :provider_timeout}
    end
  end

  defp stream(socket, [{:ping, data} | rest], consume, timer) do
    with {:ok, socket} <- SocketConnection.send_frame(socket, {:pong, data}),
         do: stream(socket, rest, consume, timer)
  end

  defp stream(socket, [frame | rest], consume, timer) do
    case Protocol.decode(frame) do
      {:ok, %{"event" => "audio", "audio" => %Msgpax.Bin{data: pcm}}}
      when byte_size(pcm) > 0 and rem(byte_size(pcm), 2) == 0 ->
        with :ok <- deliver(pcm, consume),
             {:ok, socket} <- stop_text(socket, timer),
             do: stream(socket, rest, consume, nil)

      {:ok, %{"event" => "finish", "reason" => "stop"}} ->
        :ok

      _ ->
        {:error, :provider_failure}
    end
  end

  defp stop_text(socket, nil), do: {:ok, socket}

  defp stop_text(socket, timer) do
    Process.cancel_timer(timer)
    SocketConnection.send_frame(socket, Protocol.frame(%{event: "stop"}))
  end

  defp deliver(<<chunk::binary-size(8192), rest::binary>>, consume) do
    with :ok <- consume.(chunk), do: deliver(rest, consume)
  end

  defp deliver(<<>>, _consume), do: :ok
  defp deliver(chunk, consume), do: consume.(chunk)
end
