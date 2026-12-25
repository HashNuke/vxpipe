defmodule Vxpipe.Persistence.Test.DataRequestRegistration do
  @moduledoc false
  alias Vxpipe.Persistence.{DataDestinationStore, Repo, TenantWebhookKeys}
  alias Vxpipe.Persistence.Schema.{Call, Flow, FlowRevision, Tenant}

  @now ~U[2026-12-16 12:30:00.000000Z]
  @url "https://example.com/crm"

  def tenant(name) do
    tenant = Repo.insert!(%Tenant{key: Base.encode16(:crypto.strong_rand_bytes(8)), name: name})
    :ok = TenantWebhookKeys.provision(TenantWebhookKeys.configured(Repo), tenant)
    tenant
  end

  def create(tenant) do
    flow = Repo.insert!(%Flow{tenant_id: tenant.id})

    revision =
      Repo.insert!(%FlowRevision{
        flow_id: flow.id,
        revision: 1,
        schema_version: "20260912.01",
        flow_definition: %{},
        source_digest: String.duplicate("a", 64),
        compiled_metadata: %{},
        validation_errors: []
      })

    call =
      Repo.insert!(%Call{
        public_id: Ecto.UUID.generate(),
        tenant_id: tenant.id,
        flow_revision_id: revision.id,
        participant_routes: %{},
        entry_caller: "caller",
        entry_receiver: "intake",
        initial_variables: %{},
        resolved_plan: :erlang.term_to_binary(%{}),
        plan_digest: :crypto.hash(:sha256, "plan"),
        state: :running,
        room_id: Ecto.UUID.generate(),
        incarnation_id: "rinc-example",
        incarnation_binding_verified: true,
        created_at: @now,
        started_at: @now
      })

    ctx = TenantWebhookKeys.configured(Repo)

    pin = destination(ctx, tenant.key)

    route = %{
      tenant_id: tenant.key,
      call_id: call.public_id,
      room_id: call.room_id,
      incarnation_id: call.incarnation_id,
      participant_key: "intake",
      participant_id: "part_intake",
      activation_id: "act_test"
    }

    request =
      Map.merge(route, %{
        id: Ecto.UUID.generate(),
        token_digest: :crypto.strong_rand_bytes(32),
        requested_at: @now,
        expires_at: DateTime.add(@now, 120)
      })

    %{call: call, pin: pin, route: route, request: request, ctx: ctx}
  end

  def destination(ctx, key) do
    {:ok, _} = DataDestinationStore.create(ctx, key, @url)
    {:ok, pin} = DataDestinationStore.resolve(ctx, key, @url)
    pin
  end

  def committed(request),
    do: %{
      request_id: request.id,
      committed_at: DateTime.add(request.requested_at, 2),
      queued_at: nil,
      superseded_at: nil,
      event_id: "evt_id",
      global_revision: 3,
      section_revisions: %{"crm" => 1},
      success: false
    }
end
