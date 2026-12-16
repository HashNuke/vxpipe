defmodule Vxpipe.Calls.VariableActivity do
  @moduledoc """
  Projects external writes from authorized, private variable history. Both
  inspection and publication link the changed leaves to the same snapshot.
  """

  alias Vxpipe.Calls.VariableSnapshotHistory

  @derive {Inspect, except: [:payload]}
  @enforce_keys [:id, :source, :event_id, :global_revision, :occurred_at, :action, :payload]
  defstruct @enforce_keys

  def project(%VariableSnapshotHistory{} = history, definitions) do
    # Legacy private histories without pinned declarations preserve their
    # original shape. With declarations, apply them from the baseline on.
    if definitions != nil or Enum.any?(history.snapshots, &external?/1) do
      sections = if definitions, do: definitions.sections, else: %{}

      original = Enum.sort_by(history.snapshots, & &1.global_revision)
      {projected, _} = Enum.map_reduce(original, nil, &visible(&1, sections, &2))

      updates =
        for {stored, permitted} <- Enum.zip(original, projected),
            external?(permitted),
            do: activity(permitted, action(stored.source, stored.success))

      # A hidden write may carry a newer visible value from a missing revision.
      # Keep the latest full permitted state independently of the visible events.
      snapshots = Enum.reject(projected, &hidden?/1)
      latest = List.last(projected)

      %{
        history: %VariableSnapshotHistory{snapshots: projected, latest: latest},
        visible_snapshots: snapshots,
        updates: updates
      }
    else
      %{history: history, visible_snapshots: history.snapshots, updates: []}
    end
  end

  # Only the trusted original distinguishes an engine reset from a callback
  # whose verdict was withheld by a partial projection.
  @doc false
  def action(:data_request, nil), do: :cleared
  def action(:data_request, _), do: :response
  def action(:api, _), do: :api

  defp activity(snapshot, action) do
    %__MODULE__{
      id: snapshot.id,
      source: snapshot.source,
      event_id: snapshot.event_id,
      global_revision: snapshot.global_revision,
      occurred_at: snapshot.occurred_at,
      action: action,
      payload: payload(snapshot, action)
    }
  end

  defp payload(update, action) do
    changes =
      Map.new(update.changed_paths_by_section, fn {name, paths} ->
        {name, Enum.map(paths, &%{"path" => &1, "value" => field(update, name, &1)})}
      end)

    %{
      "source" => Atom.to_string(update.source),
      "global_revision" => update.global_revision,
      "event_id" => update.event_id,
      "request_id" => update.request_id,
      "success" => update.success,
      "decision_cleared" => if(action == :cleared, do: true),
      "changes" => changes
    }
    |> Map.reject(fn {_, value} -> is_nil(value) end)
  end

  defp field(snapshot, name, path) do
    case observation(snapshot, name, path) do
      {:ok, value} -> value
      :missing -> nil
    end
  end

  @doc false
  def observation(snapshot, name, path) do
    case Map.get(snapshot.sections, name) do
      nil -> :missing
      section -> descend(section.value, path)
    end
  end

  defp descend(value, []), do: {:ok, value}

  defp descend(value, [key | rest]) when is_map(value) do
    case Map.fetch(value, key) do
      {:ok, child} -> descend(child, rest)
      :error -> :missing
    end
  end

  defp descend(_, _), do: :missing

  defp hidden?(snapshot), do: snapshot.kind == :update and is_nil(snapshot.source)
  defp external?(snapshot), do: snapshot.source in [:api, :data_request]

  defp visible(snapshot, definitions, previous) do
    sections =
      for {name, section} <- snapshot.sections,
          definition = Map.get(definitions, name),
          into: %{} do
        {name, %{section | value: select_fields(section.value, definition.schema)}}
      end

    filtered = %{snapshot | sections: sections}

    scope = path_scope(previous, snapshot, filtered)

    item =
      cond do
        external?(snapshot) -> external(snapshot, filtered, definitions, scope)
        snapshot.source in [:model, :dtmf] -> participant(snapshot, filtered, definitions, scope)
        true -> filtered
      end

    {item, {snapshot, filtered}}
  end

  # Arrays are recorded at a single path. Compare adjacent versions
  # of the section even when the archive is missing unrelated updates.
  defp path_scope({prior, shown}, snapshot, filtered) do
    fn name, path ->
      if adjacent?(prior, snapshot, name) do
        old = observation(prior, name, path)
        seen = observation(shown, name, path)
        changed? = old !== observation(snapshot, name, path)
        visible? = seen !== observation(filtered, name, path)
        change_scope(changed?, visible?, old === seen)
      else
        :visible
      end
    end
  end

  defp path_scope(nil, _, _), do: fn _, _ -> :visible end

  defp adjacent?(prior, snapshot, name) do
    prior.global_revision + 1 == snapshot.global_revision or
      case {Map.get(prior.sections, name), Map.get(snapshot.sections, name)} do
        {%{revision: old}, %{revision: current}} -> old + 1 == current
        _ -> false
      end
  end

  @doc false
  def change_scope(true, false, _), do: :hidden
  def change_scope(_, _, false), do: :partial
  def change_scope(_, _, true), do: :visible

  defp external(snapshot, filtered, definitions, scope) do
    touched = snapshot.changed_paths_by_section
    {groups, paths_visible?} = permitted_paths(touched, filtered.sections, definitions, scope)

    if map_size(groups) > 0 and visible_write?(changed?(touched), changed?(groups)) do
      original = Map.take(snapshot.sections, Map.keys(touched))
      shown = Map.take(filtered.sections, Map.keys(groups))
      complete? = paths_visible? and original === shown

      %{
        filtered
        | changed_paths_by_section: groups,
          success: outcome(complete?, snapshot.success)
      }
    else
      conceal(filtered)
    end
  end

  defp participant(original, snapshot, definitions, scope) do
    name = snapshot.section

    with {:ok, definition} <- Map.fetch(definitions, name),
         {:ok, shown} <- Map.fetch(snapshot.sections, name),
         paths = snapshot.changed_paths,
         {kept, _} = project_paths(definition.schema, paths, name, scope),
         true <- attributable?(paths, kept, shown === Map.get(original.sections, name)) do
      %{snapshot | changed_paths: kept}
    else
      _ -> conceal(snapshot)
    end
  end

  @doc false
  def attributable?(nil, nil, complete?), do: complete?
  def attributable?([], [], _), do: true
  def attributable?(_, [_ | _], _), do: true
  def attributable?(_, _, _), do: false

  defp conceal(snapshot) do
    %{
      snapshot
      | id: nil,
        source: nil,
        event_id: nil,
        request_id: nil,
        command_id: nil,
        correlation_id: nil,
        participant_id: nil,
        activation_id: nil,
        source_participant_id: nil,
        section: nil,
        section_revision: nil,
        changed_paths: nil,
        changed_paths_by_section: nil,
        success: nil
    }
  end

  # An unchanged flag can still carry a verdict. A partial selection
  # cannot establish that the viewer can see that decision field.
  @doc false
  def outcome(true, value), do: value
  def outcome(false, _), do: nil

  # An unchanged visible section cannot turn a hidden edit into a visible
  # response. A write with no changed fields anywhere is itself a receipt.
  @doc false
  def visible_write?(true, false), do: false
  def visible_write?(_, _), do: true

  defp changed?(groups), do: Enum.any?(groups, fn {_, paths} -> paths != [] end)

  defp permitted_paths(groups, sections, definitions, scope) do
    for {name, paths} <- groups, Map.has_key?(sections, name), reduce: {%{}, true} do
      {selected, complete?} ->
        {kept, visible?} = project_paths(Map.fetch!(definitions, name).schema, paths, name, scope)

        if paths == [] or kept != [] do
          {Map.put(selected, name, kept), complete? and visible?}
        else
          {selected, false}
        end
    end
  end

  # Sections always require an explicit field. Within a declared field,
  # an object without a declared shape is one leaf in VariableProperties.
  defp project_paths(_, nil, _, _), do: {nil, false}

  defp project_paths(schema, paths, name, scope) do
    projected = paths |> Enum.map(&field_path(schema, &1)) |> Enum.uniq()

    {kept, complete?} =
      for path <- projected, reduce: {[], true} do
        {kept, complete?} ->
          case path && scope.(name, path) do
            :visible -> {[path | kept], complete?}
            :partial -> {[path | kept], false}
            _ -> {kept, false}
          end
      end

    {Enum.reverse(kept), complete?}
  end

  defp field_path(%{"properties" => properties}, [key | rest]) do
    with {:ok, field} <- Map.fetch(properties, key),
         path when is_list(path) <- suffix(field, rest) do
      [key | path]
    else
      _ -> nil
    end
  end

  defp field_path(_, _), do: nil

  defp suffix(_, []), do: []

  defp suffix(schema, rest) do
    if open_object?(schema), do: [], else: field_path(schema, rest)
  end

  defp open_object?(schema) do
    map_size(Map.get(schema, "properties", %{})) == 0 and
      Map.get(schema, "additionalProperties") != false and
      Map.get(schema, "type") in [nil, "object", ["object", "null"], ["null", "object"]]
  end

  defp select_fields(nil, _), do: nil

  defp select_fields(value, schema) do
    properties = Map.get(schema, "properties", %{})

    for {key, item} <- value,
        field = Map.get(properties, key),
        into: %{},
        do: {key, select(item, field)}
  end

  defp select(value, schema) when is_map(value) do
    if open_object?(schema), do: value, else: select_fields(value, schema)
  end

  defp select(value, %{"items" => item}) when is_list(value) do
    Enum.map(value, &select(&1, item))
  end

  defp select(value, _), do: value
end
