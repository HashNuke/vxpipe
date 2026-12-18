defmodule Vxpipe.Persistence.DataDestinationCleanupTest do
  use Vxpipe.Persistence.DataCase, async: true
  alias Vxpipe.Persistence.{DataDestinationCleanup, DataDestinationStore, DataRequestStore}
  alias Vxpipe.Persistence.Schema.DataDestination
  alias Vxpipe.Persistence.Test.DataRequestRegistration, as: Registration

  setup do
    registration = Registration.create(Registration.tenant("Library"))
    Map.put(registration, :row, Repo.get!(DataDestination, registration.pin.id))
  end

  test "only marked registrations retire at ten minutes even with a running call", %{
    pin: pin,
    ctx: ctx,
    row: row
  } do
    now = DateTime.utc_now(:microsecond)
    assert :ok = DataDestinationCleanup.sweep(Repo, DateTime.add(now, 2, :hour))
    assert [^pin] = DataDestinationStore.list(ctx, pin.tenant)
    mark(row, now)
    assert :ok = DataDestinationCleanup.sweep(Repo, DateTime.add(now, 599))
    assert [^pin] = DataDestinationStore.list(ctx, pin.tenant)
    assert :ok = DataDestinationCleanup.sweep(Repo, DateTime.add(now, 600))
    assert [] = DataDestinationStore.list(ctx, pin.tenant)
    assert :ok = DataDestinationCleanup.perform(%{})
    assert Registration.destination(ctx, pin.tenant).id != pin.id
  end

  test "pinned calls stop signing and accepting callbacks at expiry even between sweeps", %{
    pin: pin,
    request: request,
    ctx: ctx,
    row: row
  } do
    now = DateTime.utc_now(:microsecond)

    sign = fn ->
      DataDestinationStore.sign_delivery(ctx, pin, request.id, "{}", DateTime.to_unix(now))
    end

    mark(row, DateTime.add(now, -540))
    assert {:ok, _} = DataRequestStore.register(Repo, pin, request)
    assert {:ok, _} = sign.()
    assert {:ok, _} = DataRequestStore.fetch(Repo, request.token_digest, request.id)
    mark(row, DateTime.add(now, -600))
    assert {:error, :not_found} = sign.()
    assert {:error, :not_found} = DataRequestStore.register(Repo, pin, request)
    assert {:error, :not_found} = DataRequestStore.fetch(Repo, request.token_digest, request.id)
  end

  defp mark(row, time), do: Repo.update!(Ecto.Changeset.change(row, retired_at: time))
end
