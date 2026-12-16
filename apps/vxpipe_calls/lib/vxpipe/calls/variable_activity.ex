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
      projected = Enum.map(original, &visible(&1, sections))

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

  defp visible(snapshot, definitions) do
    sections =
      for {name, section} <- snapshot.sections,
          definition = Map.get(definitions, name),
          into: %{} do
        {name, %{section | value: select(section.value, definition.schema)}}
      end

    filtered = %{snapshot | sections: sections}

    cond do
      external?(snapshot) -> external(snapshot, filtered, definitions)
      snapshot.source in [:model, :dtmf] -> participant(snapshot, filtered, definitions)
      true -> filtered
    end
  end

  defp external(snapshot, filtered, definitions) do
    groups = permitted_paths(snapshot.changed_paths_by_section, filtered.sections, definitions)

    if map_size(groups) > 0 do
      original = Map.take(snapshot.sections, Map.keys(snapshot.changed_paths_by_section))
      shown = Map.take(filtered.sections, Map.keys(groups))
      complete? = groups == snapshot.changed_paths_by_section and original == shown

      %{
        filtered
        | changed_paths_by_section: groups,
          success: outcome(complete?, snapshot.success)
      }
    else
      conceal(filtered)
    end
  end

  defp participant(original, snapshot, definitions) do
    name = snapshot.section

    with {:ok, definition} <- Map.fetch(definitions, name),
         {:ok, shown} <- Map.fetch(snapshot.sections, name),
         paths = snapshot.changed_paths,
         kept = paths && Enum.filter(paths, &declared?(definition.schema, &1)),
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

  defp permitted_paths(groups, sections, definitions) do
    for {name, paths} <- groups,
        Map.has_key?(sections, name),
        schema = Map.fetch!(definitions, name).schema,
        kept = Enum.filter(paths, &declared?(schema, &1)),
        paths == [] or kept != [],
        into: %{},
        do: {name, kept}
  end

  defp declared?(nil, _), do: false
  defp declared?(_, []), do: true

  defp declared?(%{"properties" => properties}, [key | rest]),
    do: declared?(Map.get(properties, key), rest)

  defp declared?(_, _), do: false

  defp select(value, schema) when is_map(value) do
    properties = Map.get(schema, "properties", %{})

    for {key, item} <- value,
        field = Map.get(properties, key),
        into: %{},
        do: {key, select(item, field)}
  end

  defp select(value, schema) when is_list(value) do
    item = Map.get(schema, "items", %{})
    Enum.map(value, &select(&1, item))
  end

  defp select(value, _), do: value
end
