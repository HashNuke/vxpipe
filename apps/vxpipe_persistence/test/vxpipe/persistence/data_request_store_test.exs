defmodule Vxpipe.Persistence.DataRequestStoreTest do
  use Vxpipe.Persistence.DataCase, async: true
  alias Vxpipe.Persistence.{CredentialKeyring, DataDestinationStore, DataRequestStore}
  alias Vxpipe.Persistence.Schema.{Call, Flow, FlowRevision, Tenant}

  @now ~U[2026-12-16 12:30:00.000000Z]
  @tenant "TENANT0000000001"
  @url "https://example.com/crm"
  @digest :crypto.hash(:sha256, "normalized")

  setup do
    tenant = Repo.insert!(%Tenant{key: @tenant, name: "Example"})
    other = Repo.insert!(%Tenant{key: "TENANT0000000002", name: "Other"})
    flow = Repo.insert!(%Flow{tenant_id: tenant.id})

    revision =
      Repo.insert!(%FlowRevision{
        flow_id: flow.id,
        revision: 1,
        schema_version: "20260912.01",
        source: %{},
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

    {:ok, keyring} = CredentialKeyring.new("key", %{"key" => :crypto.strong_rand_bytes(32)})
    ctx = [repo: Repo, keyring: keyring]

    [pin, other_pin] =
      for key <- [tenant.key, other.key] do
        {:ok, _} = DataDestinationStore.create(ctx, key, @url, %{"crm" => ["found"]})
        {:ok, pin} = DataDestinationStore.resolve(ctx, key, @url)
        pin
      end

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
        requested_at: @now,
        expires_at: DateTime.add(@now, 120)
      })

    %{call: call, pin: pin, other_pin: other_pin, route: route, request: request, ctx: ctx}
  end

  test "registration returns only reported caller identity from the exact running call", ctx do
    %{pin: pin, request: request, call: call} = ctx

    Repo.update!(
      Ecto.Changeset.change(call,
        caller_id_number: "+12025550123",
        caller_id_name: "Example",
        caller_sip_uri: "sip:example@example.com",
        incoming_to: "+12025550124"
      )
    )

    assert {:ok, facts} = DataRequestStore.register(Repo, pin, request)
    assert facts == %{caller_id_number: "+12025550123", caller_id_name: "Example"}
    assert {:ok, ^facts} = DataRequestStore.register(Repo, pin, request)
    assert {:ok, stored} = DataRequestStore.fetch(Repo, pin, request.id)
    refute inspect(stored) =~ "+1202555"
  end

  test "an immutable registration is scoped to the current incarnation, destination and requester",
       ctx do
    %{pin: pin, request: request, route: route} = ctx
    assert {:error, :not_found} = DataRequestStore.register(Repo, ctx.other_pin, request)

    assert {:error, :not_found} =
             DataRequestStore.register(Repo, pin, %{request | incarnation_id: "other"})

    assert {:error, :not_found} = DataRequestStore.register(Repo, %{pin | revision: 2}, request)
    assert {:ok, %{}} = DataRequestStore.register(Repo, pin, request)
    assert {:ok, %{}} = DataRequestStore.register(Repo, pin, request)

    assert {:error, :conflict} =
             DataRequestStore.register(Repo, pin, %{request | participant_key: "billing"})

    assert {:ok, %{target: ^route, receipt: nil}} = DataRequestStore.fetch(Repo, pin, request.id)
    assert {:error, :not_found} = DataRequestStore.fetch(Repo, ctx.other_pin, request.id)
    assert {:error, :not_found} = DataRequestStore.fetch(Repo, %{pin | revision: 2}, request.id)
    Repo.delete!(ctx.call)
    assert {:error, :not_found} = DataRequestStore.fetch(Repo, pin, request.id)
    assert Repo.aggregate("data_requests", :count) == 0
  end

  test "missing participant failure stores the first timestamp and digest without a commit",
       ctx do
    %{pin: pin, request: request} = ctx
    assert {:ok, %{}} = DataRequestStore.register(Repo, pin, request)

    failure = %{
      request_id: request.id,
      failed_at: DateTime.add(@now, 2),
      failure_reason: :participant_unavailable
    }

    assert {:error, :not_found} = DataRequestStore.record(Repo, ctx.other_pin, @digest, failure)
    assert {:ok, ^failure} = DataRequestStore.record(Repo, pin, @digest, failure)
    assert {:ok, ^failure} = DataRequestStore.record(Repo, pin, @digest, failure)

    assert {:error, :conflict} =
             DataRequestStore.record(Repo, pin, :crypto.hash(:sha256, "other"), failure)

    assert {:error, :conflict} =
             DataRequestStore.record(Repo, pin, @digest, committed(request.id))

    assert {:ok, %{receipt: ^failure, digest: @digest}} =
             DataRequestStore.fetch(Repo, pin, request.id)
  end

  test "delayed persistence can never rewind or change a terminal notification timestamp", ctx do
    %{pin: pin, request: request} = ctx
    {:ok, %{}} = DataRequestStore.register(Repo, pin, request)
    receipt = committed(request.id)
    queued = %{receipt | queued_at: DateTime.add(@now, 4)}
    assert {:ok, ^queued} = DataRequestStore.record(Repo, pin, @digest, queued)
    assert {:ok, ^queued} = DataRequestStore.record(Repo, pin, @digest, receipt)

    assert {:error, :conflict} =
             DataRequestStore.record(Repo, pin, @digest, %{
               receipt
               | superseded_at: DateTime.add(@now, 5)
             })

    assert {:error, :conflict} =
             DataRequestStore.record(Repo, pin, @digest, %{queued | success: true})

    assert {:ok, %{receipt: ^queued}} = DataRequestStore.fetch(Repo, pin, request.id)
  end

  test "disable blocks new routes and public reads but still records withdrawal of existing work",
       ctx do
    %{pin: pin, request: request} = ctx
    {:ok, %{}} = DataRequestStore.register(Repo, pin, request)
    receipt = committed(request.id)
    assert {:ok, ^receipt} = DataRequestStore.record(Repo, pin, @digest, receipt)
    assert :ok = DataDestinationStore.disable(ctx.ctx, @tenant, pin.id)

    assert {:error, :not_found} =
             DataRequestStore.register(Repo, pin, %{request | id: Ecto.UUID.generate()})

    assert {:error, :not_found} = DataRequestStore.fetch(Repo, pin, request.id)
    withdrawn = %{receipt | superseded_at: DateTime.add(@now, 7)}
    assert {:ok, ^withdrawn} = DataRequestStore.record(Repo, pin, @digest, withdrawn)
    assert {:ok, ^withdrawn} = DataRequestStore.record(Repo, pin, @digest, receipt)
  end

  test "registration fails once the current incarnation has started to hang up", ctx do
    Repo.update!(Ecto.Changeset.change(ctx.call, hangup_requested_at: @now))
    assert {:error, :not_found} = DataRequestStore.register(Repo, ctx.pin, ctx.request)
  end

  defp committed(id),
    do: %{
      request_id: id,
      committed_at: DateTime.add(@now, 2),
      queued_at: nil,
      superseded_at: nil,
      event_id: "evt_id",
      global_revision: 3,
      section_revisions: %{"crm" => 1},
      success: false
    }
end
