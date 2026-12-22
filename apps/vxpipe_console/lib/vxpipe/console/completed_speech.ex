defmodule Vxpipe.Console.CompletedSpeech do
  @moduledoc "Indexes retained final transcripts for completed audio turns without accepted input."

  alias Vxpipe.CallEngine.Archive.MessagePayload

  def index(facts) do
    facts
    |> Enum.filter(
      &(&1.kind in [
          :participant_turn_started,
          :participant_turn_completed,
          :participant_transcription_final,
          :accepted_input
        ])
    )
    |> Enum.group_by(&scope/1)
    |> Map.delete(nil)
    |> Enum.reduce(%{}, fn {_, turn}, acc -> add_turn(turn, acc) end)
  end

  defp scope(%{
         participant_id: speaker,
         connection_id: connection,
         command_id: command,
         correlation_id: turn
       })
       when is_binary(speaker) and is_binary(connection) and is_binary(command) and
              is_binary(turn),
       do: {speaker, connection, command, turn}

  defp scope(_), do: nil

  defp add_turn(turn, acc) do
    with true <- consistent_policy?(turn),
         false <- Enum.any?(turn, &(&1.kind == :accepted_input)),
         [start] <- Enum.filter(turn, &(&1.kind == :participant_turn_started)),
         %{"modality" => mode} when mode in [:audio, "audio"] <- start.payload,
         [finish] <- Enum.filter(turn, &(&1.kind == :participant_turn_completed)),
         %{id: id} <-
           turn
           |> Enum.filter(&eligible?(&1, start, finish))
           |> Enum.max_by(& &1.sequence, fn -> nil end) do
      Map.put(acc, id, start.occurred_at)
    else
      _ -> acc
    end
  end

  # Native boundary events may have no policy revision. Reject conflicts
  # between any revisions that were actually archived.
  def consistent_policy?(facts) do
    facts
    |> Enum.map(&Map.get(&1.source_policy, "media_policy_revision"))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> length() <= 1
  end

  defp eligible?(
         %{kind: :participant_transcription_final, source_policy: %{"save_transcripts" => true}} =
           fact,
         start,
         finish
       ) do
    start.sequence < fact.sequence and
      fact.sequence < finish.sequence and
      not is_nil(MessagePayload.project(fact.kind, fact.payload, fact.participant_id))
  end

  defp eligible?(_, _, _), do: false
end
