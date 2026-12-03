defmodule Vxpipe.Providers.Zenmux.TTSStream do
  @moduledoc false

  alias Vxpipe.CallEngine.Speech.PCMStream

  @maximum_frame 1_400_000
  @maximum_delta 131_072
  @derive {Inspect, only: [:phase, :size]}
  defstruct phase: :audio, pcm: %PCMStream{}, size: 0, line: [], data: [], cr?: false

  def new, do: %__MODULE__{}
  def feed(state, chunk), do: lines(state, chunk, [])
  def finish(%{phase: :complete, size: 0}), do: :ok
  def finish(_), do: {:error, :incomplete_stream}

  defp lines(state, "", chunks), do: {:ok, state, Enum.reverse(chunks)}

  defp lines(%{cr?: true} = state, <<"\n", rest::binary>>, chunks),
    do: lines(%{state | cr?: false}, rest, chunks)

  defp lines(%{cr?: true} = state, rest, chunks),
    do: lines(%{state | cr?: false}, rest, chunks)

  defp lines(state, input, chunks) do
    case :binary.match(input, ["\r", "\n"]) do
      :nomatch when state.size + byte_size(input) <= @maximum_frame ->
        {:ok, %{state | line: [input | state.line], size: state.size + byte_size(input)},
         Enum.reverse(chunks)}

      {size, 1} when state.size + size <= @maximum_frame ->
        <<part::binary-size(^size), ending, rest::binary>> = input
        line = IO.iodata_to_binary(Enum.reverse([part | state.line]))
        state = %{state | line: [], size: state.size + size + 1, cr?: ending == 13}

        with {:ok, state, audio} <- field(state, line) do
          lines(state, rest, Enum.reverse(audio, chunks))
        end

      _ ->
        {:error, :invalid_stream}
    end
  end

  defp field(%{data: data} = state, "") do
    dispatch(%{state | data: [], size: 0}, data |> Enum.reverse() |> Enum.join("\n"))
  end

  defp field(state, "data:" <> value),
    do: {:ok, %{state | data: [field_value(value) | state.data]}, []}

  defp field(state, "event:" <> value) do
    if field_value(value) == "error", do: {:error, :provider_failure}, else: {:ok, state, []}
  end

  defp field(state, _), do: {:ok, state, []}
  defp field_value(" " <> value), do: value
  defp field_value(value), do: value
  defp dispatch(state, ""), do: {:ok, state, []}
  defp dispatch(%{phase: :done} = state, "[DONE]"), do: {:ok, %{state | phase: :complete}, []}

  defp dispatch(%{phase: :audio} = state, data) do
    case JSON.decode(data) do
      {:ok, %{"error" => _}} ->
        {:error, :provider_failure}

      {:ok, %{"type" => "speech.audio.delta"} = event} ->
        delta(state, event)

      {:ok, %{"type" => "speech.audio.done"}} ->
        with :ok <- PCMStream.finish(state.pcm), do: {:ok, %{state | phase: :done}, []}

      {:ok, %{"type" => type}} when type in ["error", "speech.audio.error", "speech.error"] ->
        {:error, :provider_failure}

      {:ok, %{"type" => type}} when is_binary(type) ->
        {:ok, state, []}

      _ ->
        {:error, :invalid_stream}
    end
  end

  defp dispatch(_, _), do: {:error, :invalid_stream}

  defp delta(state, %{"mime_type" => mime, "audio" => encoded})
       when is_binary(mime) and is_binary(encoded) and byte_size(encoded) <= 174_764 do
    with true <- valid_mime?(mime),
         {:ok, bytes} <- Base.decode64(encoded),
         true <- byte_size(bytes) in 1..@maximum_delta,
         {:ok, pcm, chunks} <- PCMStream.feed(state.pcm, bytes) do
      {:ok, %{state | pcm: pcm}, chunks}
    else
      _ -> {:error, :invalid_stream}
    end
  end

  defp delta(_, _), do: {:error, :invalid_stream}

  defp valid_mime?(mime) do
    case mime |> String.downcase() |> String.split(";") |> Enum.map(&String.trim/1) do
      ["audio/l16" | params] ->
        Enum.sort(params) in [["rate=24000"], ["channels=1", "rate=24000"]]

      _ ->
        false
    end
  end
end
