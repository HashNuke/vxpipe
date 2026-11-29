defmodule Vxpipe.Providers.Zenmux.TTSRequest do
  @moduledoc false
  alias Vxpipe.Providers.Zenmux.{TTS, TTSStream}

  def run(%TTS{} = config, text, consume) do
    into = fn {:data, bytes}, {request, response} ->
      stream = Req.Response.get_private(response, :zenmux_stream, TTSStream.new())

      with true <- event_stream?(response),
           {:ok, next, chunks} <- TTSStream.feed(stream, bytes),
           true <- Enum.all?(chunks, &(consume.(&1) == :ok)) do
        {:cont, {request, Req.Response.put_private(response, :zenmux_stream, next)}}
      else
        _ -> {:halt, {request, Req.Response.put_private(response, :zenmux_stream, :failed)}}
      end
    end

    with :ok <- TTS.validate_text(text),
         {:ok, response} <-
           Req.post(config.endpoint,
             headers: [
               {"authorization", "Bearer " <> config.api_key},
               {"accept", "text/event-stream"}
             ],
             json: TTS.request_body(config, text),
             into: into,
             decode_body: false,
             redirect: false,
             retry: false,
             connect_options: [timeout: 5_000],
             receive_timeout: 60_000
           ),
         true <- event_stream?(response),
         :ok <- TTSStream.finish(Req.Response.get_private(response, :zenmux_stream)) do
      :ok
    else
      _ -> {:error, :provider_unavailable}
    end
  rescue
    _ -> {:error, :provider_unavailable}
  end

  defp event_stream?(%{status: 200} = response) do
    case Req.Response.get_header(response, "content-type") do
      [value] ->
        value |> String.split(";", parts: 2) |> hd() |> String.trim() |> String.downcase() ==
          "text/event-stream"

      _ ->
        false
    end
  end

  defp event_stream?(_), do: false
end
