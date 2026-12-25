defmodule Vxpipe.Gateway.FlowJSON do
  @moduledoc "Public flow projections shared by product adapters."

  alias Vxpipe.Calls.{FlowErrors, FlowPage, FlowRevision}

  def page(%FlowPage{} = page) do
    %{
      tenant: Map.take(page.tenant, [:key, :name, :timezone]),
      flows: Enum.map(page.flows, &summary/1),
      pagination: %{
        page: page.page,
        page_size: page.page_size,
        total: page.total,
        total_pages: page.total_pages
      }
    }
  end

  def read(%{flow: stored, latest_revision: latest, published_revision: published} = result) do
    %{
      flow:
        stored
        |> revision()
        |> Map.merge(%{latest_revision: latest, published_revision: published})
        |> Map.merge(Map.take(result, [:voice_summaries, :participant_key_floor]))
    }
  end

  def revision(%FlowRevision{} = revision),
    do: Map.put(write_revision(revision), :flow_definition, revision.flow_definition)

  def write_revision(%FlowRevision{} = revision) do
    %{
      flow_id: revision.flow_id,
      revision: revision.revision,
      schema_version: revision.schema_version,
      source_digest: revision.source_digest,
      published: not is_nil(revision.published_at),
      published_at: if(revision.published_at, do: DateTime.to_iso8601(revision.published_at)),
      validation_errors: FlowErrors.validation_errors(revision.validation_errors),
      validation_warnings: revision.validation_warnings,
      routes:
        Enum.map(
          revision.routes,
          &%{
            participant_key: &1.key,
            participant_ref: &1.participant_ref,
            published: not is_nil(&1.published_at)
          }
        )
    }
    |> with_publication(revision.publication, revision.tenant_timezone)
  end

  defp with_publication(result, nil, _timezone), do: result

  defp with_publication(result, publication, timezone) do
    Map.put(result, :publication, %{
      timezone: timezone,
      version: publication.version,
      revision: publication.revision,
      unpublished_changes: publication.unpublished_changes,
      draft_saved_at: DateTime.to_iso8601(publication.draft_saved_at),
      history:
        Enum.map(publication.history, fn event ->
          %{version: event.version, published_at: DateTime.to_iso8601(event.published_at)}
        end)
    })
  end

  defp summary(flow) do
    %{
      id: flow.id,
      name: flow.name,
      latest_revision: flow.latest_revision,
      published_revision: flow.published_revision,
      call_count: flow.call_count,
      updated_at: DateTime.to_iso8601(flow.updated_at)
    }
    |> with_summary_publication(flow)
  end

  defp with_summary_publication(result, %{unpublished_changes: nil}), do: result

  defp with_summary_publication(result, flow),
    do:
      Map.merge(result, %{
        published_version: flow.published_version,
        unpublished_changes: flow.unpublished_changes
      })
end
