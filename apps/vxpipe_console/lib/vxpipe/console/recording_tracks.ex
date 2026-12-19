defmodule Vxpipe.Console.RecordingTracks do
  @moduledoc "Aligns permitted mono tracks to a common clock for playback and download."
  alias Vxpipe.Calls.CallArtifact
  alias Vxpipe.Console.CallRecording.Source
  alias Vxpipe.Console.RecordingTimeline
  @frame_bytes 2
  @maximum_read_bytes 1_048_576
  @channels 1

  def eligible(artifacts) when is_list(artifacts) do
    with_objects = Enum.filter(artifacts, &is_map(&1.object_reference))

    cond do
      with_objects == [] and artifacts != [] ->
        {:error, :recording_unavailable}

      true ->
        non_empty = Enum.filter(with_objects, &non_empty_track?/1)

        if non_empty == [] do
          {:ok, []}
        else
          individuals = Enum.reject(non_empty, &(&1.kind == :full_mix))

          if individuals == [] do
            {:ok, non_empty}
          else
            {:ok, individuals}
          end
        end
    end
  end

  defp non_empty_track?(%{
         started_offset_samples: started,
         ended_offset_samples: ended,
         sample_count: count
       })
       when is_integer(started) and started >= 0 and is_integer(ended) and ended > started and
              is_integer(count) and count > 0,
       do: true

  defp non_empty_track?(_), do: false

  def align([]), do: {:error, :no_recording_artifacts}

  def align(sources) do
    with {:ok, ordered} <- order(sources),
         {:ok, zero, timeline_samples} <- timeline(ordered),
         {:ok, framed} <- frame(ordered, zero, timeline_samples) do
      {:ok, framed, zero, timeline_samples}
    end
  end

  defp order(sources) do
    if Enum.all?(sources, &match?(%Source{}, &1)) do
      ordered =
        Enum.sort_by(sources, fn source ->
          room_rank = if source.kind == :room_track, do: 0, else: 1
          {room_rank, source.started_offset_samples, source.id}
        end)

      {:ok, ordered}
    else
      {:error, :unsupported_recording_layout}
    end
  end

  defp timeline([_first | _] = sources) do
    zero = Enum.min_by(sources, & &1.started_offset_samples).started_offset_samples
    maximum = Enum.max_by(sources, & &1.ended_offset_samples).ended_offset_samples

    cond do
      not (is_integer(zero) and zero >= 0 and is_integer(maximum) and maximum > zero) ->
        {:error, :unsupported_recording_layout}

      maximum - zero <= 0 ->
        {:error, :unsupported_recording_layout}

      true ->
        {:ok, zero, maximum - zero}
    end
  end

  defp frame([first | _] = ordered, zero, timeline_samples) do
    ordered
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {source, index}, {:ok, acc} ->
      case frame_track(source, index, zero, timeline_samples, first.sample_rate) do
        {:ok, track} -> {:cont, {:ok, [track | acc]}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, reversed} -> {:ok, Enum.reverse(reversed)}
      {:error, _reason} = error -> error
    end
  end

  defp frame_track(source, index, zero, timeline_samples, room_rate) do
    with true <-
           source.sample_rate == room_rate and room_rate in [16_000, 48_000] and
             source.channels == @channels and
             source.sample_format == :s16le,
         {:ok, segments} <-
           RecordingTimeline.global_segments(source, zero, timeline_samples, @frame_bytes) do
      {:ok,
       %{
         source: source,
         track_number: index,
         track_uid: index,
         name: CallArtifact.track_name(source),
         segments: List.to_tuple(segments),
         reader: source.reader
       }}
    else
      _invalid -> {:error, :unsupported_recording_layout}
    end
  end

  def read_audio(track, global_first, length) do
    read_audio_segments(
      track.segments,
      track.reader,
      global_first,
      global_first + length,
      []
    )
  end

  defp read_audio_segments(_segments, _reader, cursor, stop, acc) when cursor >= stop do
    {:ok, acc |> Enum.reverse() |> IO.iodata_to_binary()}
  end

  defp read_audio_segments(segments, reader, cursor, stop, acc) do
    case find_segment(segments, cursor, 0, tuple_size(segments) - 1) do
      nil ->
        {:error, :unsupported_recording_layout}

      %{kind: :silence} = segment ->
        length = min(stop, segment.first + segment.length) - cursor

        read_audio_segments(segments, reader, cursor + length, stop, [
          :binary.copy(<<0>>, length) | acc
        ])

      %{kind: :object} = segment ->
        length = min(@maximum_read_bytes, min(stop, segment.first + segment.length) - cursor)
        object_first = segment.object_first + cursor - segment.first

        case Vxpipe.Console.CallRecording.Reader.read_range(
               reader,
               object_first,
               object_first + length - 1
             ) do
          {:ok, chunk} when byte_size(chunk) == length ->
            read_audio_segments(segments, reader, cursor + length, stop, [chunk | acc])

          {:ok, _chunk} ->
            {:error, :invalid_recording_range}

          {:error, _reason} = error ->
            error
        end
    end
  end

  defp find_segment(_segments, _offset, low, high) when low > high, do: nil

  defp find_segment(segments, offset, low, high) do
    index = div(low + high, 2)
    segment = elem(segments, index)

    cond do
      offset < segment.first -> find_segment(segments, offset, low, index - 1)
      offset >= segment.first + segment.length -> find_segment(segments, offset, index + 1, high)
      true -> segment
    end
  end
end
