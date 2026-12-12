defmodule Vxpipe.CallEngine.ProcessNamesTest do
  use ExUnit.Case, async: false
  alias Vxpipe.CallEngine.ProcessNames

  test "one configured namespace supports current holder lookup and restart" do
    key = {:speech, "tenant", "room", "agent", :tts}
    assert {:via, ProcessNames.RegistryAdapter, ^key} = name = ProcessNames.name(key)
    assert ProcessNames.whereis(key) == nil
    owner = self()

    init = fn ->
      send(owner, {:started, self()})
      {make_ref(), :initial}
    end

    first = start_supervised!(%{id: key, start: {Agent, :start_link, [init, [name: name]]}})
    assert_receive {:started, ^first}
    assert {:error, {:already_started, ^first}} = Agent.start_link(init, name: name)
    assert ProcessNames.whereis(key) == first
    {old_generation, :initial} = Agent.get(name, & &1)
    monitor = Process.monitor(first)
    Process.exit(first, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^first, :killed}
    assert_receive {:started, next}, 1000
    assert next != first
    assert ProcessNames.whereis(key) == next
    assert :stale = update_holder(name, old_generation)
    assert {generation, :initial} = Agent.get(next, & &1)
    assert :ok = update_holder(name, generation)
    assert {^generation, :changed} = Agent.get(next, & &1)
    stop_supervised!(key)
    assert ProcessNames.whereis(key) == nil
  end

  defp update_holder(name, expected) do
    Agent.get_and_update(name, fn
      {^expected, _} -> {:ok, {expected, :changed}}
      state -> {:stale, state}
    end)
  end

  test "selection ignores a dead holder while the registry partition is processing its exit" do
    key = {:speech, "t", "partition", "p", :tts}
    name = ProcessNames.name(key)

    child = %{
      id: key,
      start: {Agent, :start_link, [fn -> :ready end, [name: name]]},
      restart: :temporary
    }

    first = start_supervised!(child)
    monitor = Process.monitor(first)
    [{_, partition, _, _}] = Supervisor.which_children(Vxpipe.CallEngine.RoomRegistry)

    # Keep the dead row visible until the adapter has filtered it. This case
    # runs synchronously and always resumes the shared partition.
    :ok = :sys.suspend(partition)

    next =
      try do
        Process.exit(first, :kill)
        assert_receive {:DOWN, ^monitor, :process, ^first, :killed}
        assert [] = ProcessNames.select_participant("t", "partition", "p")
        assert is_nil(ProcessNames.whereis(key))
        start_supervised!(child, id: :replacement)
      after
        :ok = :sys.resume(partition)
      end

    _ = :sys.get_state(partition)
    assert [{^key, ^next}] = ProcessNames.select_participant("t", "partition", "p")
  end

  test "selection lists only matching speech and send fails for an absent holder" do
    keys = [
      {:speech, "t", "r", "p", :tts},
      {:speech, "t", "r", "p", :sts},
      {:speech, "t", "r", "p", :stt, "c1"},
      {:speech, "t", "r", "p", :stt, "c2"}
    ]

    other = [
      {:speech, "x", "r", "p", :tts},
      {:speech, "t", "x", "p", :tts},
      {:speech, "t", "r", "x", :tts},
      {:speech, "t", "r", "p", :internal}
    ]

    {:via, adapter, key} = ProcessNames.name(hd(keys))
    for k <- keys ++ other, do: assert(:yes == adapter.register_name(k, self()))

    assert Enum.sort(ProcessNames.select_participant("t", "r", "p")) ==
             Enum.sort(Enum.map(keys, &{&1, self()}))

    adapter.send(key, :delivered)
    assert_receive :delivered
    adapter.unregister_name(key)
    assert ProcessNames.whereis(key) == nil
    assert catch_error(adapter.send(key, :absent))
  end
end
