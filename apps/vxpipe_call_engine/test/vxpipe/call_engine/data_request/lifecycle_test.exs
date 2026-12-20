defmodule Vxpipe.CallEngine.DataRequest.LifecycleTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.DataRequest.Lifecycle

  test "an expired automatic window cannot be spent by a new model invocation" do
    initial = Lifecycle.new(%{timeout_seconds: 1, retry_limit: 2, retry_mode: :automatic})
    assert {:dispatch, id, first} = Lifecycle.admit(initial, "first", 0)
    assert {:reply, :pending, _} = Lifecycle.admit(first, "early", 999)
    assert {:reply, :exhausted, closed} = Lifecycle.admit(first, "try-to-bypass", 1_000)
    assert closed.id == id
    assert closed.attempts == 1
    assert {:reply, :requested, ^closed} = Lifecycle.admit(closed, "first", 2_000)
  end

  test "replays do not renew windows or consume retry budget, even after rejection" do
    initial = Lifecycle.new(%{timeout_seconds: 120, retry_limit: 1})
    assert {:dispatch, id, first} = Lifecycle.admit(initial, "original", 0)
    assert id =~ ~r/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/
    assert first.deadline == 120_000
    assert {:reply, :pending, waiting} = Lifecycle.admit(first, "wait", 1)
    assert {:ok, rejected} = Lifecycle.settle(waiting, id, false, 2)
    assert {:reply, :pending, rejected} = Lifecycle.admit(rejected, "after", 119_999)
    assert {:reply, :requested, ^rejected} = Lifecycle.admit(rejected, "original", 120_000)
    assert {:reply, :pending, ^rejected} = Lifecycle.admit(rejected, "wait", 120_000)
    assert {:dispatch, second, retried} = Lifecycle.admit(rejected, "fresh", 120_000)
    refute id == second
    assert retried.success == nil
    assert {:error, :expired} = Lifecycle.settle(retried, id, true, 120_001)
    assert {:error, :expired} = Lifecycle.settle(retried, second, true, 240_000)
    assert {:reply, :exhausted, _} = Lifecycle.admit(retried, "last", 240_000)
  end

  test "success survives handoffs until invalidated and invalidation never resets budget" do
    initial = Lifecycle.new(%{timeout_seconds: 1, retry_limit: 0})
    {:dispatch, id, first} = Lifecycle.admit(initial, "start", 100)
    assert {:ok, success} = Lifecycle.settle(first, id, true, 1099)
    assert {:reply, :succeeded, _} = Lifecycle.admit(success, "next", 400_000)
    invalid = Lifecycle.invalidate(success)
    assert invalid.success == nil
    assert {:reply, :exhausted, _} = Lifecycle.admit(invalid, "again", 400_001)
    assert {:error, :expired} = Lifecycle.settle(Lifecycle.invalidate(first), id, true, 200)
  end
end
