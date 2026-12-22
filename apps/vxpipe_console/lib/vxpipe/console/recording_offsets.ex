defmodule Vxpipe.Console.RecordingOffsets do
  @moduledoc "Matches spoken transcript turns to the room clock of the permitted playback mix."

  alias Vxpipe.Console.RecordingTracks

  def for_call(result, "recorded", finals) do
    facts = result.history.facts

    with %{occurred_at: opened} <- Enum.find(facts, &(&1.kind == :room_opened)),
         {:ok, [_ | _] = tracks} <- RecordingTracks.eligible(result.artifacts) do
      zero = Enum.min_by(tracks, & &1.started_offset_samples).started_offset_samples
      by_speaker = Enum.group_by(tracks, & &1.participant_id)
      times = Enum.reduce(facts, native_times(facts, by_speaker), &index_time/2)

      for entry <- result.history.timeline,
          entry.kind in [:accepted_input, :agent_output_generated] or is_map_key(finals, entry.id),
          is_binary(entry.participant_id),
          at = Map.get_lazy(finals, entry.id, fn -> speech_start(times, entry) end),
          at != nil,
          track <- Map.get(by_speaker, entry.participant_id, []),
          track.kind == :participant_track,
          sample = seek_sample(track, entry, times, opened, at),
          covered?(track, sample),
          into: %{} do
        {entry.id, div((sample - zero) * 1000, track.sample_rate)}
      end
    else
      _ -> %{}
    end
  end

  def for_call(_, _, _), do: %{}

  # Synthesized sentences can share a turn. Native speech is archived by turn.
  defp index_time(
         %{kind: :agent_output_delivery_started, payload: %{"output_id" => id}} = fact,
         acc
       )
       when is_binary(id) do
    acc
    |> Map.put_new({:output, fact.participant_id, id}, fact.occurred_at)
    |> Map.put({:playing, fact.participant_id}, {id, turn_scope(fact)})
  end

  defp index_time(
         %{kind: :agent_output_delivered, payload: %{"output_id" => id}} = fact,
         acc
       )
       when is_binary(id) do
    speaker = fact.participant_id
    scope = turn_scope(fact)
    {playing, acc} = Map.pop(acc, {:playing, speaker})
    {last, acc} = Map.pop(acc, {:last_delivery, speaker})
    acc = Map.put_new(acc, {:delivered, speaker, id}, fact.occurred_at)

    if scope && playing == {id, scope} do
      acc = Map.put(acc, {:last_delivery, speaker}, {id, scope, fact.occurred_at})

      case last do
        {previous, ^scope, at} when previous != id ->
          Map.put_new(acc, {:preceding, speaker, id}, at)

        _ ->
          acc
      end
    else
      acc
    end
  end

  defp index_time(%{kind: :participant_turn_started, payload: %{"modality" => mode}} = fact, acc)
       when mode in [:audio, "audio"], do: put_start(acc, :accepted_input, fact)

  defp index_time(%{kind: :agent_output_delivery_started} = fact, acc),
    do: put_start(acc, :agent_output_generated, fact)

  defp index_time(_, acc), do: acc

  defp native_times(facts, by_speaker) do
    facts
    |> Enum.filter(
      &(&1.kind in [
          :agent_output_delivery_started,
          :agent_output_generated,
          :agent_turn_completed
        ])
    )
    |> Enum.filter(&match?([%{reconnection: 0}], Map.get(by_speaker, &1.participant_id)))
    |> Enum.group_by(
      &{&1.participant_id, &1.activation_id, &1.connection_id, &1.command_id, &1.correlation_id}
    )
    |> Enum.reduce(%{}, &native_turn/2)
  end

  defp native_turn(
         {scope,
          [
            %{kind: :agent_output_delivery_started} = start,
            %{kind: :agent_output_generated, payload: %{"will_be_spoken" => true}} = output,
            %{kind: :agent_turn_completed, payload: %{"outcome" => "completed"}} = finish
          ]},
         acc
       ) do
    if Vxpipe.Console.CompletedSpeech.consistent_policy?([start, output, finish]) and
         not Map.has_key?(start.payload, "output_id") and
         Enum.all?(Tuple.to_list(scope), &is_binary/1) do
      acc
      |> Map.put({:native_start, output.id}, start.occurred_at)
      |> Map.put({:native_finish, output.id}, finish.occurred_at)
    else
      acc
    end
  end

  defp native_turn(_, acc), do: acc

  defp turn_scope(fact) do
    revision = Map.get(fact.source_policy, "media_policy_revision")

    if is_binary(fact.correlation_id) and is_binary(fact.activation_id) and
         is_binary(fact.connection_id) and is_integer(revision) do
      {fact.correlation_id, fact.activation_id, fact.connection_id, revision}
    end
  end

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
      do:
        Map.get(
          starts,
          {:output, entry.participant_id, entry.id},
          Map.get(starts, {:native_start, entry.id}, by_turn)
        ),
      else: by_turn
  end

  # A delivery event can precede the next 20 ms frame on the room clock.
  # The same output must span that frame and the target must be recorded.
  defp seek_sample(track, entry, times, opened, at) do
    sample = room_sample(at, opened, track.sample_rate)

    case Map.get(times, {:native_finish, entry.id}) do
      nil -> sentence_sample(track, entry, times, opened, at, sample)
      finish -> native_sample(track, sample, room_sample(finish, opened, track.sample_rate))
    end
  end

  # Native delivery can precede capture by three mixer frames. Never cross
  # completion or use the next turn to bridge a longer gap.
  defp native_sample(track, sample, finish) do
    first =
      Enum.find_value(track.gaps, max(sample, track.started_offset_samples), fn
        %{"offset_samples" => start, "sample_count" => count}
        when start <= sample and sample < start + count ->
          start + count

        _ ->
          nil
      end)

    if seekable?(sample, first, finish, track.sample_rate), do: first, else: sample
  end

  @doc false
  def seekable?(sample, first, finish, rate),
    do: sample >= 0 and first > sample and first - sample <= div(rate * 3, 50) and first < finish

  defp sentence_sample(track, entry, times, opened, at, sample) do
    with :agent_output_generated <- entry.kind,
         0 <- track.reconnection,
         ^at <- Map.get(times, {:output, entry.participant_id, entry.id}),
         first <-
           first_frame(
             track,
             sample,
             opened,
             Map.get(times, {:preceding, entry.participant_id, entry.id})
           ),
         true <- sample >= 0 and (first - sample) in 1..div(track.sample_rate, 50),
         %DateTime{} = finish <- Map.get(times, {:delivered, entry.participant_id, entry.id}),
         true <- room_sample(finish, opened, track.sample_rate) > first do
      first
    else
      _ -> sample
    end
  end

  # Only a recorded preceding sentence in the same turn can establish a
  # pause. A standalone output in a gap never skips ahead to later audio.
  defp first_frame(track, sample, opened, %DateTime{} = prior) do
    previous = room_sample(prior, opened, track.sample_rate)

    Enum.find_value(track.gaps, track.started_offset_samples, fn
      %{"offset_samples" => start, "sample_count" => count}
      when previous <= start and start <= sample and sample < start + count ->
        if covered?(track, previous - 1), do: start + count

      _ ->
        nil
    end)
  end

  defp first_frame(track, _, _, _), do: track.started_offset_samples

  defp room_sample(time, opened, rate),
    do: div(DateTime.diff(time, opened, :microsecond) * rate, 1_000_000)

  defp covered?(track, sample) do
    sample >= track.started_offset_samples and sample < track.ended_offset_samples and
      not Enum.any?(track.gaps, fn %{"offset_samples" => start, "sample_count" => count} ->
        sample >= start and sample < start + count
      end)
  end
end
