defmodule Vxpipe.Persistence.Integration.DataRequestTransactionTest do
  use ExUnit.Case, async: false
  alias Ecto.Adapters.SQL.Sandbox
  alias Vxpipe.Persistence.{DataRequestStore, Repo}
  alias Vxpipe.Persistence.Test.DataRequestRegistration

  @moduletag :integration
  @digest :crypto.hash(:sha256, "normalized")

  setup do
    :ok = Sandbox.checkout(Repo, sandbox: false)

    tenant = DataRequestRegistration.tenant("Lookup")

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn -> Repo.delete!(tenant) end)
    end)

    DataRequestRegistration.create(tenant)
  end

  test "a delayed initial receipt cannot read past queue acceptance in progress", c do
    assert {:ok, _} = DataRequestStore.register(Repo, c.pin, c.request)
    first = DataRequestRegistration.committed(c.request)
    queued = %{first | queued_at: DateTime.add(first.committed_at, 1)}
    replay = fn -> DataRequestStore.record(Repo, c.pin, @digest, first) end
    assert {:ok, ^first} = replay.()

    assert_serialized(
      fn -> assert {:ok, ^queued} = DataRequestStore.record(Repo, c.pin, @digest, queued) end,
      replay
    )

    assert {:ok, ^queued} = replay.()

    assert {:ok, %{receipt: ^queued}} =
             DataRequestStore.fetch(Repo, c.request.token_digest, c.request.id)
  end

  test "an overlapping hangup fences registration before any delivery", c do
    register = fn -> DataRequestStore.register(Repo, c.pin, c.request) end

    assert_serialized(
      fn ->
        Repo.update!(Ecto.Changeset.change(c.call, hangup_requested_at: c.request.requested_at))
      end,
      register
    )

    assert {:error, :not_found} = register.()

    assert {:error, :not_found} =
             DataRequestStore.fetch(Repo, c.request.token_digest, c.request.id)
  end

  # Hold the first transaction open. A second connection must wait to read
  # its result, even if the previous committed row looks like an exact replay.
  defp assert_serialized(first, concurrent) do
    supervisor = start_supervised!({Task.Supervisor, name: __MODULE__.Transactions})

    assert {:ok, _} =
             Repo.transaction(fn ->
               first.()

               other =
                 Task.Supervisor.async(supervisor, fn ->
                   concurrent_transaction(concurrent)
                 end)

               assert Task.await(other, 3_000) == :lock_not_available
             end)
  end

  defp concurrent_transaction(operation) do
    Sandbox.unboxed_run(Repo, fn ->
      Repo.transaction(fn ->
        Repo.query!("SET LOCAL lock_timeout = '150ms'")
        operation.()
      end)
    end)
  rescue
    error in Postgrex.Error -> error.postgres.code
  end
end
