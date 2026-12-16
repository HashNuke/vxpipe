defmodule Vxpipe.Persistence.CallDetailsVariablesProjection do
  @moduledoc false

  alias Vxpipe.Calls.{CallTimeline, VariableActivity, VariableProperties, VariableSnapshot}
  alias Vxpipe.Persistence.CallDetailsSourceRead
  alias Vxpipe.Persistence.CallDetailsTimestamp

  @spec project(CallDetailsSourceRead.t()) :: map()
  def project(%CallDetailsSourceRead{variable_snapshots: snapshots} = read) do
    projection = VariableActivity.project(snapshots, read.call.plan.call_variables)
    history = projection.history

    %{
      "latest_revision" => latest_revision(history.latest),
      "sections" => latest_sections(history.latest),
      "properties" =>
        VariableProperties.project(
          read.call.plan.call_variables,
          history,
          CallTimeline.targets(read.facts, projection.updates)
        ),
      "history" => Enum.map(projection.visible_snapshots, &snapshot/1)
    }
    |> put_updates(Enum.map(projection.updates, &update/1))
  end

  # Preserve older documents when no external response exists.
  @doc false
  def put_updates(variables, []), do: variables

  def put_updates(variables, updates), do: Map.put(variables, "updates", updates)

  defp update(snapshot) do
    snapshot.payload
    |> Map.put("id", snapshot.id)
    |> Map.put("occurred_at", CallDetailsTimestamp.format(snapshot.occurred_at))
  end

  defp snapshot(%VariableSnapshot{} = snapshot) do
    compact(%{
      "id" => snapshot.id,
      "kind" => Atom.to_string(snapshot.kind),
      "revision" => snapshot.global_revision,
      "section" => snapshot.section,
      "section_revision" => snapshot.section_revision,
      "occurred_at" => CallDetailsTimestamp.format(snapshot.occurred_at),
      "participant_id" => snapshot.participant_id,
      "activation_id" => snapshot.activation_id,
      "source_participant_id" => snapshot.source_participant_id,
      "command_id" => snapshot.command_id,
      "correlation_id" => snapshot.correlation_id,
      "source" => snapshot.source && Atom.to_string(snapshot.source),
      "event_id" => snapshot.event_id,
      "changed_paths" => snapshot.changed_paths,
      "request_id" => snapshot.request_id,
      "success" => snapshot.success,
      "changed_paths_by_section" => snapshot.changed_paths_by_section,
      "source_policy" => snapshot.source_policy,
      "sections" => section_documents(snapshot.sections)
    })
  end

  defp latest_revision(nil), do: nil
  defp latest_revision(snapshot), do: snapshot.global_revision

  defp latest_sections(nil), do: %{}

  defp latest_sections(snapshot) do
    Map.new(snapshot.sections, fn {name, section} -> {name, section.value} end)
  end

  defp section_documents(sections) do
    Map.new(sections, fn {name, section} ->
      {name, %{"revision" => section.revision, "value" => section.value}}
    end)
  end

  defp compact(map), do: Map.reject(map, fn {_key, value} -> is_nil(value) end)
end
