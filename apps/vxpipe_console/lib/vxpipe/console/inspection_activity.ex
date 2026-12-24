defmodule Vxpipe.Console.InspectionActivity do
  @moduledoc "Annotates already-visible content from current turn boundaries, independently of audio playback."

  @closed [:agent_turn_completed, :agent_turn_failed, :agent_turn_interrupted]
  @delivery [:agent_output_delivery_started, :agent_output_delivery_progressed]
  @kinds @closed ++
           @delivery ++
           [
             :agent_output_generated,
             :agent_output_delivered,
             :participant_turn_started,
             :participant_turn_completed,
             :connection_detached,
             :participant_left,
             :participant_joined
           ]

  def project(response, %{call: %{state: :running}, history: history}) do
    active =
      history.facts
      |> Enum.filter(&(&1.kind in @kinds))
      |> Enum.sort_by(& &1.sequence)
      |> Enum.reduce(%{}, &observe/2)

    response
    |> Map.update!("participants", &Enum.map(&1, fn person -> speaker(person, active) end))
    |> Map.update!("timeline", &Enum.map(&1, fn row -> message(row, active) end))
  end

  def project(response, _result), do: response

  defp observe(%{kind: kind, participant_id: id}, active)
       when kind in [:participant_left, :participant_joined], do: Map.delete(active, id)

  defp observe(%{kind: :connection_detached, connection_id: leg}, active) when is_binary(leg),
    do: Map.reject(active, fn {_, state} -> state.connection == leg end)

  defp observe(%{participant_id: id, correlation_id: turn} = fact, active)
       when is_binary(id) and is_binary(turn) do
    current = Map.get(active, id)

    state =
      if match?(%{turn: ^turn}, current),
        do: current,
        else: %{connection: fact.connection_id, turn: turn, speaking: false, output: nil}

    case fact.kind do
      :agent_output_generated ->
        Map.put(active, id, %{state | output: fact.sequence})

      kind when kind in @delivery ->
        Map.put(active, id, %{state | speaking: true})

      :agent_output_delivered ->
        if match?(%{turn: ^turn}, current),
          do: Map.put(active, id, %{state | speaking: false}),
          else: active

      :participant_turn_started ->
        if fact.payload["modality"] in ["audio", :audio],
          do: Map.put(active, id, %{state | speaking: true}),
          else: Map.delete(active, id)

      _ ->
        if match?(%{turn: ^turn}, current), do: Map.delete(active, id), else: active
    end
  end

  defp observe(_, active), do: active

  defp speaker(%{"id" => id, "value" => %{"state" => "listening"}} = person, active) do
    case active do
      %{^id => %{speaking: true}} -> put_in(person, ["value", "state"], "speaking")
      _ -> person
    end
  end

  defp speaker(person, _), do: person

  defp message(
         %{"kind" => "message", "source_sequence" => seq, "value" => %{"participant_id" => id}} =
           row,
         active
       )
       when is_integer(seq) do
    case active do
      %{^id => %{output: ^seq}} -> put_in(row, ["value", "state"], "streaming")
      _ -> row
    end
  end

  defp message(row, _), do: row
end
