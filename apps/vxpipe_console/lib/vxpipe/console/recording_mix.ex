defmodule Vxpipe.Console.RecordingMix do
  @moduledoc "A seekable mono playback mix read directly from the authorized recording tracks."
  @behaviour Vxpipe.Console.CallRecording.Reader

  alias Vxpipe.Console.{RecordingTracks, RecordingWave}

  def wave(sources) do
    with {:ok, [first | _] = tracks, zero, samples} <- RecordingTracks.align(sources) do
      RecordingWave.new(%{
        first.source
        | reader: {__MODULE__, tracks},
          gaps: [],
          sample_count: samples,
          started_offset_samples: zero,
          ended_offset_samples: zero + samples
      })
    end
  end

  @impl true
  def read_range(tracks, first, last) do
    # Mix complete signed samples even for a request starting or ending mid-sample.
    skip = rem(first, 2)
    start = first - skip
    size = last - first + 1
    length = size + skip + rem(last + 1, 2)

    with {:ok, chunks} <- read_tracks(tracks, start, length) do
      {:ok, binary_part(mix(chunks, length), skip, size)}
    end
  end

  defp read_tracks(tracks, start, length) do
    Enum.reduce_while(tracks, {:ok, []}, fn track, {:ok, chunks} ->
      case RecordingTracks.read_audio(track, start, length) do
        {:ok, payload} -> {:cont, {:ok, [payload | chunks]}}
        error -> {:halt, error}
      end
    end)
  end

  defp mix([single], _length), do: single

  defp mix(chunks, length) do
    for offset <- 0..(length - 2)//2, into: <<>> do
      total =
        Enum.reduce(chunks, 0, fn chunk, sum ->
          <<_::binary-size(^offset), sample::little-signed-16, _::binary>> = chunk
          sum + sample
        end)

      <<clamp(total)::little-signed-16>>
    end
  end

  defp clamp(value), do: value |> max(-32_768) |> min(32_767)
end
