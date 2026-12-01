defmodule Vxpipe.Gateway.CallSpecJSON do
  @moduledoc "Public call-spec projections shared by product adapters."

  alias Vxpipe.Calls.{CallSpecErrors, CallSpecPage, CallSpecRevision}

  def page(%CallSpecPage{} = page) do
    %{
      tenant: %{key: page.tenant.key, name: page.tenant.name},
      call_specs: Enum.map(page.call_specs, &summary/1),
      pagination: %{
        page: page.page,
        page_size: page.page_size,
        total: page.total,
        total_pages: page.total_pages
      }
    }
  end

  def read(%{call_spec: stored, latest_revision: latest, published_revision: published} = result) do
    %{
      call_spec:
        stored
        |> revision()
        |> Map.merge(%{latest_revision: latest, published_revision: published})
        |> Map.merge(Map.take(result, [:voice_summaries]))
    }
  end

  def revision(%CallSpecRevision{} = revision),
    do: Map.put(write_revision(revision), :source, revision.source)

  def write_revision(%CallSpecRevision{} = revision) do
    %{
      call_spec_id: revision.call_spec_id,
      revision: revision.revision,
      schema_version: revision.schema_version,
      source_digest: revision.source_digest,
      published: not is_nil(revision.published_at),
      published_at: if(revision.published_at, do: DateTime.to_iso8601(revision.published_at)),
      validation_errors: CallSpecErrors.validation_errors(revision.validation_errors),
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
    |> with_publication(revision.publication)
  end

  defp with_publication(result, nil), do: result

  defp with_publication(result, publication) do
    Map.put(result, :publication, %{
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

  defp summary(spec) do
    %{
      id: spec.id,
      name: spec.name,
      latest_revision: spec.latest_revision,
      published_revision: spec.published_revision,
      call_count: spec.call_count,
      updated_at: DateTime.to_iso8601(spec.updated_at)
    }
    |> with_summary_publication(spec)
  end

  defp with_summary_publication(result, %{unpublished_changes: nil}), do: result

  defp with_summary_publication(result, spec),
    do:
      Map.merge(result, %{
        published_version: spec.published_version,
        unpublished_changes: spec.unpublished_changes
      })
end
