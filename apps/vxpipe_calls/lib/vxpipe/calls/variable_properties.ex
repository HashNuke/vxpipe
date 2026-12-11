defmodule Vxpipe.Calls.VariableProperties do
  @moduledoc "Projects declared variable leaves and their last recorded writer."

  alias Vxpipe.Calls.CallTimeline

  def project(nil, _history, _targets), do: %{}

  def project(%{sections: sections}, history, targets) do
    setters =
      history.snapshots
      |> Enum.sort_by(& &1.global_revision)
      |> Enum.reduce(%{}, &record(&1, &2, targets))

    Map.new(sections, fn {section, definition} ->
      properties =
        for path <- leaves(definition.schema, []), path != [] do
          %{"path" => path, "last_setter" => Map.get(setters, {section, path})}
        end

      {section, properties}
    end)
  end

  defp record(%{changed_paths: [_ | _] = paths} = update, setters, targets) do
    item =
      case update.source do
        :dtmf -> Map.get(targets.presses, update.event_id)
        :model -> CallTimeline.tool_target(targets, update.event_id, update)
      end

    setter = %{
      "source" => Atom.to_string(update.source),
      "event_id" => update.event_id,
      "conversation_item_id" => item
    }

    Enum.reduce(paths, setters, &Map.put(&2, {update.section, &1}, setter))
  end

  defp record(_snapshot, setters, _targets), do: setters

  defp leaves(%{"properties" => properties}, path) when map_size(properties) > 0 do
    properties
    |> Enum.sort()
    |> Enum.flat_map(fn {key, schema} -> leaves(schema, path ++ [key]) end)
  end

  defp leaves(_schema, path), do: [path]
end
