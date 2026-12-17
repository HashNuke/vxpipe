defmodule Vxpipe.Persistence.DataDestinationCleanupTest do
  use Vxpipe.Persistence.DataCase, async: false
  alias Vxpipe.Persistence.{DataDestinationCleanup, DataDestinationStore}
  alias Vxpipe.Persistence.Schema.{Flow, FlowRevision}
  alias Vxpipe.Persistence.Test.DataRequestRegistration, as: Registration

  test "retirement respects latest drafts, publications and calls across flows within a tenant" do
    tenant = Registration.tenant("Library")
    %{call: call, pin: pin, ctx: ctx} = Registration.create(tenant)
    other = Registration.tenant("Other")
    Registration.destination(ctx, other.key)
    assert :ok = DataDestinationCleanup.perform(%{})
    assert [_] = DataDestinationStore.list(ctx, other.key)
    old = Repo.get!(FlowRevision, call.flow_revision_id)
    source = source(pin.url)
    update(old, source: source)
    flow = update(Repo.get!(Flow, old.flow_id), published_revision_id: old.id)
    next = revision(old, flow.id, 2, %{})
    sweep()
    assert [] = DataDestinationStore.list(ctx, other.key)
    assert [^pin] = DataDestinationStore.list(ctx, tenant.key)
    update(flow, published_revision_id: next.id)
    # Only the ongoing call still needs the old source.
    sweep()
    assert [^pin] = DataDestinationStore.list(ctx, tenant.key)
    # After the call ends a second flow can still own the same URL.
    shared = Repo.insert!(%Flow{tenant_id: tenant.id})
    revision(old, shared.id, 1, source)
    Repo.delete!(call)
    sweep()
    assert [^pin] = DataDestinationStore.list(ctx, tenant.key)
    revision(old, shared.id, 2, %{})
    sweep()
    assert [] = DataDestinationStore.list(ctx, tenant.key)
  end

  test "an older publication alone retains a removed draft URL" do
    tenant = Registration.tenant("Library")
    %{call: call, pin: pin, ctx: ctx} = Registration.create(tenant)
    old = Repo.get!(FlowRevision, call.flow_revision_id)
    Repo.delete!(call)
    update(old, source: source(pin.url))
    flow = update(Repo.get!(Flow, old.flow_id), published_revision_id: old.id)
    next = revision(old, flow.id, 2, %{})
    sweep()
    assert [^pin] = DataDestinationStore.list(ctx, tenant.key)
    update(flow, published_revision_id: next.id)
    sweep()
    assert [] = DataDestinationStore.list(ctx, tenant.key)
  end

  defp source(url) do
    binding = %{"tool" => "data_request", "settings" => %{"url" => url}}
    %{"participants" => %{"a" => %{"tools" => %{"data_request" => binding}}}}
  end

  defp sweep,
    do:
      assert(
        :ok == DataDestinationCleanup.sweep(Repo, DateTime.add(DateTime.utc_now(), 2, :hour))
      )

  defp update(row, attrs), do: Repo.update!(Ecto.Changeset.change(row, attrs))

  defp revision(old, flow, number, source) do
    Repo.insert!(%FlowRevision{
      flow_id: flow,
      revision: number,
      schema_version: old.schema_version,
      source: source,
      source_digest: old.source_digest,
      compiled_metadata: %{},
      validation_errors: []
    })
  end
end
