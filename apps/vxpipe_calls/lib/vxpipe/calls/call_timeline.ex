defmodule Vxpipe.Calls.CallTimeline do
  @moduledoc "Builds an ordered inspection timeline from permitted persisted history."

  alias Vxpipe.Calls.{CallFact, CallTimelineEntry, HistoryCursor, VariableSnapshot}

  @tool_terminal_kinds [
    :tool_call_completed,
    :tool_call_failed,
    :tool_call_cancelled
  ]

  @spec project([CallFact.t()], [VariableSnapshot.t()], keyword()) :: [CallTimelineEntry.t()]
  def project(facts, snapshots, options \\ []) when is_list(facts) and is_list(snapshots) do
    tool_starts = tool_starts(facts)
    source = Keyword.get(options, :source, :persisted)

    fact_entries =
      Enum.map(facts, fn fact ->
        interval_options = Keyword.put(observed_interval(fact, tool_starts), :source, source)
        CallTimelineEntry.from_fact(fact, interval_options)
      end)

    snapshot_entries =
      Enum.map(snapshots, &CallTimelineEntry.from_variable_snapshot(&1, source: source))

    Enum.sort_by(fact_entries ++ snapshot_entries, &sort_key/1, order(options))
  end

  @doc "Identifies a tool call within its originating participant, activation and command."
  def tool_key(entry),
    do: {entry.participant_id, entry.activation_id, entry.command_id, entry.tool_call_id}

  def tool_entity_id({nil, nil, nil, "tool:" <> _ = id}),
    do: "tool:legacy:" <> Base.url_encode64(id, padding: false)

  def tool_entity_id({nil, nil, nil, id}), do: id

  def tool_entity_id(key) do
    encoded = key |> Tuple.to_list() |> JSON.encode!() |> Base.url_encode64(padding: false)
    "tool:scoped:" <> encoded
  end

  @doc "Indexes visible conversation items by their original event identities."
  def targets(facts, updates \\ []) do
    tools =
      facts
      |> Enum.filter(
        &(&1.kind in [:tool_call_started | @tool_terminal_kinds] and is_binary(&1.tool_call_id))
      )
      |> Enum.map(&tool_key/1)
      |> Enum.uniq()
      |> Enum.group_by(&elem(&1, 3))

    presses =
      for %{kind: :keypad_pressed, id: id, payload: %{"event_id" => event}} <- facts,
          into: %{},
          do: {event, id}

    external =
      for %{source: source, event_id: event, global_revision: revision, id: id} <- updates,
          source in [:data_request, :api],
          into: %{},
          do: {event, {source, revision, id}}

    %{tools: tools, presses: presses, external: external}
  end

  @doc false
  def external_target(source, revision, {source, revision, id}), do: id
  def external_target(_, _, _), do: nil

  def tool_target(targets, event, owner) do
    candidates =
      Enum.filter(Map.get(targets.tools, event, []), fn {participant, activation, _, _} ->
        compatible?(participant, owner.participant_id) and
          compatible?(activation, owner.activation_id)
      end)

    case candidates do
      [key] ->
        tool_entity_id(key)

      keys ->
        Enum.find_value(keys, fn {_, _, command, _} = key ->
          if is_binary(command) and command == owner.command_id, do: tool_entity_id(key)
        end)
    end
  end

  defp compatible?(left, right), do: is_nil(left) or is_nil(right) or left == right

  defp tool_starts(facts) do
    Map.new(
      Enum.flat_map(facts, fn
        %CallFact{kind: :tool_call_started, tool_call_id: tool_call_id} = fact
        when is_binary(tool_call_id) ->
          [{tool_key(fact), fact}]

        _fact ->
          []
      end)
    )
  end

  defp observed_interval(
         %CallFact{kind: kind, tool_call_id: tool_call_id} = terminal,
         tool_starts
       )
       when kind in @tool_terminal_kinds and is_binary(tool_call_id) do
    case Map.fetch(tool_starts, tool_key(terminal)) do
      {:ok, started} -> duration_options(started, terminal)
      :error -> []
    end
  end

  defp observed_interval(_fact, _tool_starts), do: []

  defp duration_options(started, terminal) do
    duration_microseconds = DateTime.diff(terminal.occurred_at, started.occurred_at, :microsecond)

    if duration_microseconds >= 0 do
      [
        observed_duration_ms: div(duration_microseconds, 1_000),
        duration_basis: :source_timestamps
      ]
    else
      []
    end
  end

  defp sort_key(entry) do
    HistoryCursor.timeline_key(
      entry.occurred_at,
      entry.source_sequence,
      entry.variable_revision,
      entry.id
    )
  end

  defp order(options) do
    case Keyword.get(options, :order, :asc) do
      :asc -> :asc
      :desc -> :desc
    end
  end
end
