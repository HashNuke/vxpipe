defmodule Vxpipe.Calls.FlowGuardrailIds do
  @moduledoc "Assigns guardrail question IDs when saving a flow revision."

  alias Vxpipe.CallEngine.Error

  @events ~w(before_turn after_turn before_outgoing_transfer)

  def supported?(%{"schema_version" => "20261128.01"}), do: true
  def supported?(_), do: false

  def has_guardrail_questions?(flow_definition), do: rows(flow_definition) != []

  def known_ids(flow_definition) do
    owners = Map.new(people(flow_definition), fn {ref, _} -> {ref, MapSet.new()} end)

    Enum.reduce(rows(flow_definition), owners, fn
      %{owner: owner, id: {:ok, id}}, acc when is_binary(id) ->
        Map.update!(acc, owner, &MapSet.put(&1, id))

      _, acc ->
        acc
    end)
  end

  def assign_new(flow_definition, generator) do
    questions = rows(flow_definition)

    case Enum.find(questions, &(&1.id != :error)) do
      nil -> allocate(flow_definition, questions, %{}, generator)
      row -> invalid(row, "must not include an ID on creation; IDs are assigned by the backend")
    end
  end

  def assign_update(flow_definition, known, generator) do
    questions = rows(flow_definition)

    with :ok <- verify(flow_definition, questions, known) do
      allocate(flow_definition, questions, known, generator)
    end
  end

  # New IDs were already assigned before the conflicting insert. Only the IDs
  # supplied by the caller must survive in the newly winning predecessor.
  def verify_persisted(flow_definition, winning, original) do
    original_ids = all_ids(original)
    winning_ids = all_ids(winning)

    {existing, generated} =
      Enum.split_with(rows(flow_definition), fn %{id: {:ok, id}} -> MapSet.member?(original_ids, id) end)

    case Enum.find(generated, fn %{id: {:ok, id}} -> MapSet.member?(winning_ids, id) end) do
      nil -> verify(flow_definition, existing, winning)
      row -> invalid(row, "conflicts with a question assigned by another save")
    end
  end

  # Leave malformed participants, event lists and questions intact for the
  # flow validator. Both validation and assignment visit the same paths.
  defp rows(flow_definition) do
    for {owner, %{"guardrails" => guardrails}} <- Enum.sort(people(flow_definition)),
        is_map(guardrails),
        event <- @events,
        list = Map.get(guardrails, event),
        is_list(list),
        {question, index} <- Enum.with_index(list),
        is_map(question) do
      %{owner: owner, event: event, index: index, id: Map.fetch(question, "id")}
    end
  end

  defp people(%{"participants" => participants}) when is_map(participants), do: participants
  defp people(_), do: %{}

  defp verify(flow_definition, questions, known) do
    # A one-to-one rename may retain IDs. An existing owner's incoming IDs
    # can never establish ownership for a second participant.
    owners =
      for {owner, ids} <- known, id <- ids, reduce: %{} do
        acc -> Map.update(acc, id, [owner], &[owner | &1])
      end

    references = for %{id: {:ok, id}} = row <- questions, do: {row, id}

    moves =
      for {row, id} <- references,
          [previous] <- [Map.get(owners, id, [])],
          row.owner != previous,
          do: {previous, row.owner}

    renames =
      moves
      |> Enum.uniq()
      |> Enum.filter(fn {previous, current} ->
        not Map.has_key?(people(flow_definition), previous) and not Map.has_key?(known, current)
      end)

    destinations = Enum.group_by(Enum.uniq(moves), &elem(&1, 0), &elem(&1, 1))
    origins = Enum.group_by(Enum.uniq(moves), &elem(&1, 1), &elem(&1, 0))

    allowed =
      for {old, new} <- renames,
          destinations[old] == [new],
          origins[new] == [old],
          into: %{},
          do: {new, old}

    Enum.reduce_while(references, MapSet.new(), fn {row, id}, seen ->
      old = Map.get(allowed, row.owner, row.owner)

      cond do
        not is_binary(id) or not Map.has_key?(owners, id) ->
          {:halt, invalid(row, "must reference a stored question")}

        old not in Map.fetch!(owners, id) ->
          {:halt, invalid(row, "must reference a question stored for this participant")}

        MapSet.member?(seen, {row.owner, id}) ->
          {:halt, invalid(row, "must be unique within the participant")}

        true ->
          {:cont, MapSet.put(seen, {row.owner, id})}
      end
    end)
    |> case do
      %MapSet{} -> :ok
      error -> error
    end
  end

  defp allocate(flow_definition, questions, known, generator) do
    {assigned, _used} =
      Enum.reduce(questions, {flow_definition, all_ids(known)}, fn
        %{id: :error} = row, {flow_definition, used} ->
          id = fresh_id(generator, used)
          path = ["participants", row.owner, "guardrails", row.event, Access.at(row.index), "id"]
          {put_in(flow_definition, path, id), MapSet.put(used, id)}

        _, state ->
          state
      end)

    {:ok, assigned}
  end

  defp fresh_id(generator, used) do
    id = generator.()
    if MapSet.member?(used, id), do: fresh_id(generator, used), else: id
  end

  defp all_ids(known), do: Enum.reduce(Map.values(known), MapSet.new(), &MapSet.union/2)

  def default_id, do: "q_" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)

  defp invalid(row, reason) do
    path = [
      "participants",
      row.owner,
      "guardrails",
      row.event,
      Integer.to_string(row.index),
      "id"
    ]

    {:error,
     Error.new(:invalid_flow, "The flow is invalid.",
       details: %{"path" => path, "reason" => reason}
     )}
  end
end
