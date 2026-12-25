defmodule Vxpipe.Persistence.Integration.CallChangesTest do
  use ExUnit.Case, async: false
  alias Ecto.Adapters.SQL.Sandbox
  alias Vxpipe.Persistence.{CallChanges, Repo, Schema.CallFact, Test.DataRequestRegistration}
  @moduletag :integration

  test "a second connection observes committed history and lifecycle changes without payloads" do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    tenant = DataRequestRegistration.tenant("Observer")
    on_exit(fn -> Sandbox.unboxed_run(Repo, fn -> Repo.delete!(tenant) end) end)
    %{call: call} = DataRequestRegistration.create(tenant)
    listener = start_supervised!(CallChanges)
    topic = "vxc_#{tenant.key}_#{call.public_id}"
    {:ok, ^listener, ref} = CallChanges.subscribe(tenant.key, call.public_id)

    {:ok, other} =
      Postgrex.Notifications.listen(listener, "vxc_0000000000000000_#{call.public_id}")

    fact = %CallFact{
      call_id: call.id,
      public_id: "one",
      kind: "message",
      sequence: 1,
      room_id: call.room_id,
      incarnation_id: call.incarnation_id,
      occurred_at: call.created_at,
      source_policy: %{},
      payload: %{"text" => "private"}
    }

    Repo.transaction(fn ->
      Repo.insert!(fact)
      Repo.rollback(:cancel)
    end)

    Repo.transaction(fn ->
      Repo.insert!(fact)
      Repo.insert!(%{fact | sequence: 2, public_id: "two"})
    end)

    assert_receive {:notification, ^listener, ^ref, ^topic, ""}, 1500
    Repo.update!(Ecto.Changeset.change(call, state: :ended, ended_at: DateTime.utc_now()))
    assert_receive {:notification, ^listener, ^ref, ^topic, ""}, 1500
    refute_receive {:notification, ^listener, ^ref, _, _}
    refute_receive {:notification, ^listener, ^other, _, _}
  end
end
