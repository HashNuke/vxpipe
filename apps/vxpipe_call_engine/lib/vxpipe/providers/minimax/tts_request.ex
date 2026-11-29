defmodule Vxpipe.Providers.MiniMax.TTSRequest do
  @moduledoc "One supervised request task owns the WebSocket and waits for downstream PCM credit."
  alias Vxpipe.CallEngine.Speech.SocketConnection
  alias Vxpipe.Providers.MiniMax.TTS

  def run(config, text, consume) do
    connection = %{
      url: config.endpoint,
      headers: [{"authorization", "Bearer " <> config.api_key}]
    }

    with {:ok, socket, frames} <- SocketConnection.open(connection, receive_timeout: 10_000) do
      try do
        chunks = text |> String.graphemes() |> Enum.chunk_every(256) |> Enum.map(&Enum.join/1)
        pump(socket, frames, {:connecting, TTS.start_message(config), chunks}, consume)
      after
        SocketConnection.close(socket)
      end
    end
  end

  defp pump(socket, [], phase, consume) do
    receive do
      message ->
        with {:ok, socket, frames} <- SocketConnection.receive_frames(socket, message) do
          pump(socket, frames, phase, consume)
        end
    after
      10_000 -> {:error, :provider_timeout}
    end
  end

  defp pump(socket, [{:ping, body} | rest], phase, consume) do
    with {:ok, socket} <- SocketConnection.send_frame(socket, {:pong, body}),
         do: pump(socket, rest, phase, consume)
  end

  defp pump(socket, [{:text, body} | rest], phase, consume) do
    with {:ok, signal} <- decode(body) do
      case advance(signal, phase, consume) do
        {:send, message, next} ->
          with {:ok, socket} <-
                 SocketConnection.send_frame(socket, {:text, JSON.encode!(message)}),
               do: pump(socket, rest, next, consume)

        {:wait, next} ->
          pump(socket, rest, next, consume)

        terminal ->
          terminal
      end
    end
  end

  defp pump(_, _, _, _), do: {:error, :provider_failure}

  defp advance("connected_success", {:connecting, start, chunks}, _),
    do: {:send, start, {:starting, chunks}}

  defp advance("task_started", {:starting, chunks}, _), do: submit(chunks)

  defp advance({:chunk, audio, final}, {:speaking, chunks} = phase, consume) do
    with :ok <- credit(audio, consume) do
      if final, do: submit(chunks), else: {:wait, phase}
    end
  end

  defp advance("task_finished", :draining, _), do: :ok
  defp advance(_, _, _), do: {:error, :provider_failure}

  defp credit(<<>>, _), do: :ok
  # Limit each delivery to 100 ms so cancellation remains responsive even when
  # the upstream server coalesces an entire segment into one message.
  defp credit(<<frame::binary-size(4800), rest::binary>>, consume) do
    with :ok <- consume.(frame), do: credit(rest, consume)
  end

  defp credit(pcm, consume), do: consume.(pcm)

  defp submit([text | rest]),
    do: {:send, %{event: "task_continue", text: text}, {:speaking, rest}}

  defp submit([]), do: {:send, %{event: "task_finish"}, :draining}

  def decode(body) when is_binary(body) and byte_size(body) <= 2_100_000 do
    with {:ok, message} when is_map(message) <- JSON.decode(body),
         %{"status_code" => 0} <- Map.get(message, "base_resp", %{"status_code" => 0}),
         true <- expected_format?(Map.get(message, "extra_info", %{})) do
      signal(event(message), message)
    else
      _ -> {:error, :provider_failure}
    end
  end

  def decode(_), do: {:error, :provider_failure}

  defp event(%{"event" => event}), do: event
  defp event(%{"is_final" => final}) when is_boolean(final), do: "task_continued"
  defp event(_), do: nil

  defp expected_format?(metadata) when is_map(metadata) do
    Map.get(metadata, "audio_format", "pcm") == "pcm" and
      Map.get(metadata, "audio_sample_rate", 24_000) == 24_000 and
      Map.get(metadata, "audio_channel", 1) == 1
  end

  defp expected_format?(_), do: false

  defp signal(event, _) when event in ["connected_success", "task_started", "task_finished"],
    do: {:ok, event}

  defp signal("task_continued", message) do
    with final when is_boolean(final) <- Map.get(message, "is_final", false),
         data when is_map(data) or is_nil(data) <- message["data"],
         hex when is_binary(hex) <- Map.get(data || %{}, "audio", ""),
         true <- byte_size(hex) <= 2_097_152 and (hex != "" or final),
         {:ok, pcm} <- Base.decode16(hex, case: :mixed),
         true <- rem(byte_size(pcm), 2) == 0 do
      {:ok, {:chunk, pcm, final}}
    else
      _ -> {:error, :provider_failure}
    end
  end

  defp signal(_, _), do: {:error, :provider_failure}
end
