defmodule Vxpipe.Console.RecordingOffsets do
  @moduledoc "Matches spoken transcript turns to the room clock of the permitted playback mix."

  alias Vxpipe.Console.RecordingTracks

  def for_call(result, "recorded") do
    facts = result.history.facts

    with %{occurred_at: opened} <- Enum.find(facts, &(&1.kind == :room_opened)),
         {:ok, [_ | _] = tracks} <- RecordingTracks.eligible(result.artifacts) do
      zero = Enum.min_by(tracks, & &1.started_offset_samples).started_offset_samples
      by_speaker = Enum.group_by(tracks, & &1.participant_id)
      starts = Enum.reduce(facts, %{}, &index_start/2)

      for entry <- result.history.timeline,
          entry.kind in [:accepted_input, :agent_output_generated],
          is_binary(entry.participant_id),
          at = speech_start(starts, entry),
          at != nil,
          track <- Map.get(by_speaker, entry.participant_id, []),
          track.kind == :participant_track,
          sample = div(DateTime.diff(at, opened, :microsecond) * track.sample_rate, 1_000_000),
          covered?(track, sample),
          into: %{} do
        {entry.id, div((sample - zero) * 1000, track.sample_rate)}
      end
    else
      _ -> %{}
    end
  end

  def for_call(_, _), do: %{}

  # Synthesized sentences can share a turn. Native speech is archived by turn.
  defp index_start(
         %{kind: :agent_output_delivery_started, payload: %{"output_id" => id}} = fact,
         acc
       )
       when is_binary(id),
       do: Map.put_new(acc, {:output, fact.participant_id, id}, fact.occurred_at)

  defp index_start(%{kind: :participant_turn_started, payload: %{"modality" => mode}} = fact, acc)
       when mode in [:audio, "audio"], do: put_start(acc, :accepted_input, fact)

  defp index_start(%{kind: :agent_output_delivery_started} = fact, acc),
    do: put_start(acc, :agent_output_generated, fact)

  defp index_start(_, acc), do: acc

  defp put_start(acc, kind, %{correlation_id: id} = fact) when is_binary(id) do
    Map.put_new(acc, {kind, fact.participant_id, id}, fact.occurred_at)
  end

  defp put_start(acc, _, _), do: acc

  defp speech_start(_, %{kind: :agent_output_generated, payload: %{"will_be_spoken" => false}}),
    do: nil

  defp speech_start(_, %{kind: :accepted_input, payload: %{"modality" => mode}})
       when mode in ["text", :text], do: nil

  defp speech_start(starts, entry) do
    by_turn = Map.get(starts, {entry.kind, entry.participant_id, entry.correlation_id})

    if entry.kind == :agent_output_generated,
      do: Map.get(starts, {:output, entry.participant_id, entry.id}, by_turn),
      else: by_turn
  end

  defp covered?(track, sample) do
    sample >= track.started_offset_samples and sample < track.ended_offset_samples and
      not Enum.any?(track.gaps, fn %{"offset_samples" => start, "sample_count" => count} ->
        sample >= start and sample < start + count
      end)
  end
end
