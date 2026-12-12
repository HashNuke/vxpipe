defmodule Vxpipe.CallEngine.ProcessNamesTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.ProcessNames

  test "one configured namespace supports current holder lookup and restart" do
    key = {:speech, "tenant", "room", "agent", :tts}
    assert {:via, ProcessNames.RegistryAdapter, ^key} = name = ProcessNames.name(key)
    assert ProcessNames.whereis(key) == nil
    owner = self()

    init = fn ->
      send(owner, {:started, self()})
      :ok
    end

    first = start_supervised!(%{id: key, start: {Agent, :start_link, [init, [name: name]]}})
    assert_receive {:started, ^first}
    assert {:error, {:already_started, ^first}} = Agent.start_link(init, name: name)
    assert ProcessNames.whereis(key) == first
    monitor = Process.monitor(first)
    Process.exit(first, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^first, :killed}
    assert_receive {:started, next}, 1000
    assert next != first
    assert ProcessNames.whereis(key) == next
    assert Agent.get(name, & &1) == :ok
    stop_supervised!(key)
    assert ProcessNames.whereis(key) == nil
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
