defmodule Vxpipe.Calls.VariableProperties do
  @moduledoc "Projects declared variable leaves and their last recorded writer."

  alias Vxpipe.Calls.{CallTimeline, VariableActivity}

  def project(nil, _history, _targets), do: %{}

  def project(%{sections: sections}, history, targets) do
    {setters, _last} =
      history.snapshots
      |> Enum.sort_by(& &1.global_revision)
      |> Enum.reduce({%{}, nil}, fn update, {setters, previous} ->
        retained = retain_unchanged(setters, previous, update)
        {record(update, retained, targets), update}
      end)

    Map.new(sections, fn {section, definition} ->
      properties =
        for path <- leaves(definition.schema, []), path != [] do
          %{"path" => path, "last_setter" => Map.get(setters, {section, path})}
        end

      {section, properties}
    end)
  end

  # An intermediate revision can be absent, or its event hidden. Remove
  # outdated links at the first differing observation so a later return
  # to the same value cannot restore a previous writer.
  defp retain_unchanged(setters, %{sections: _} = previous, %{sections: _} = current) do
    Map.reject(setters, fn {{name, path}, _} ->
      VariableActivity.observation(previous, name, path) !==
        VariableActivity.observation(current, name, path)
    end)
  end

  defp retain_unchanged(setters, _, _), do: setters

  defp record(%{source: source, changed_paths_by_section: groups} = update, setters, targets)
       when source in [:data_request, :api] and is_map(groups) do
    visible = Map.get(targets.external, update.event_id)
    item = CallTimeline.external_target(source, update.global_revision, visible)
    record_paths(groups, update, setters, item)
  end

  defp record(%{changed_paths: [_ | _] = paths} = update, setters, targets) do
    item =
      case update.source do
        :dtmf -> Map.get(targets.presses, update.event_id)
        :model -> CallTimeline.tool_target(targets, update.event_id, update)
      end

    record_paths(%{update.section => paths}, update, setters, item)
  end

  defp record(_snapshot, setters, _targets), do: setters

  defp record_paths(groups, update, setters, item) do
    setter = %{
      "source" => Atom.to_string(update.source),
      "event_id" => update.event_id,
      "conversation_item_id" => item
    }

    for {section, paths} <- groups, path <- paths, reduce: setters do
      acc -> Map.put(acc, {section, path}, setter)
    end
  end

  defp leaves(%{"properties" => properties}, path) when map_size(properties) > 0 do
    properties
    |> Enum.sort()
    |> Enum.flat_map(fn {key, schema} -> leaves(schema, path ++ [key]) end)
  end

  defp leaves(_schema, path), do: [path]
end
