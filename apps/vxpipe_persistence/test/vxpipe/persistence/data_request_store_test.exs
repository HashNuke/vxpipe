defmodule Vxpipe.Persistence.DataRequestStoreTest do
  use Vxpipe.Persistence.DataCase, async: true
  alias Vxpipe.Persistence.{DataDestinationStore, DataRequestStore}
  alias Vxpipe.Persistence.Schema.DataRequest
  alias Vxpipe.Persistence.Test.DataRequestRegistration

  @now ~U[2026-12-16 12:30:00.000000Z]
  @digest :crypto.hash(:sha256, "normalized")

  setup do
    tenant = DataRequestRegistration.tenant("Example")
    other = DataRequestRegistration.tenant("Other")
    fixture = DataRequestRegistration.create(tenant)
    Map.put(fixture, :other_pin, DataRequestRegistration.destination(fixture.ctx, other.key))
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
    assert {:ok, stored} = DataRequestStore.fetch(Repo, request.token_digest, request.id)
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

    assert {:ok, %{destination: ^pin, target: ^route, receipt: nil}} =
             DataRequestStore.fetch(Repo, request.token_digest, request.id)

    assert {:error, :not_found} =
             DataRequestStore.fetch(Repo, :crypto.strong_rand_bytes(32), request.id)

    Repo.delete!(ctx.call)
    assert {:error, :not_found} = DataRequestStore.fetch(Repo, request.token_digest, request.id)
    assert Repo.get(DataRequest, request.id) == nil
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
             DataRequestStore.record(
               Repo,
               pin,
               @digest,
               DataRequestRegistration.committed(request)
             )

    assert {:ok, %{receipt: ^failure, digest: @digest}} =
             DataRequestStore.fetch(Repo, request.token_digest, request.id)
  end

  test "delayed persistence can never rewind or change a terminal notification timestamp", ctx do
    %{pin: pin, request: request} = ctx
    {:ok, %{}} = DataRequestStore.register(Repo, pin, request)
    receipt = DataRequestRegistration.committed(request)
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

    assert {:ok, %{receipt: ^queued}} =
             DataRequestStore.fetch(Repo, request.token_digest, request.id)
  end

  test "disable blocks new routes and public reads but still records withdrawal of existing work",
       ctx do
    %{pin: pin, request: request} = ctx
    {:ok, %{}} = DataRequestStore.register(Repo, pin, request)
    receipt = DataRequestRegistration.committed(request)
    assert {:ok, ^receipt} = DataRequestStore.record(Repo, pin, @digest, receipt)
    assert :ok = DataDestinationStore.disable(ctx.ctx, pin.tenant, pin.id)

    assert {:error, :not_found} =
             DataRequestStore.register(Repo, pin, %{request | id: Ecto.UUID.generate()})

    assert {:error, :not_found} = DataRequestStore.fetch(Repo, request.token_digest, request.id)
    withdrawn = %{receipt | superseded_at: DateTime.add(@now, 7)}
    assert {:ok, ^withdrawn} = DataRequestStore.record(Repo, pin, @digest, withdrawn)
    assert {:ok, ^withdrawn} = DataRequestStore.record(Repo, pin, @digest, receipt)
  end

  test "registration fails once the current incarnation has started to hang up", ctx do
    Repo.update!(Ecto.Changeset.change(ctx.call, hangup_requested_at: @now))
    assert {:error, :not_found} = DataRequestStore.register(Repo, ctx.pin, ctx.request)
  end
end
