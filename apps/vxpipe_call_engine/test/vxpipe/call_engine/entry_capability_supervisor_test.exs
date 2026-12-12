defmodule Vxpipe.CallEngine.EntryCapabilitySupervisorTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.Entry.CapabilitySupervisor
  alias Vxpipe.CallEngine.Participant.Snapshot
  alias Vxpipe.CallEngine.{ParticipantSupervisor, RoomRegistry, TestAudioOutputSink}

  test "departing Entry stops its playback workers with its participant subtree" do
    activation = "activation-#{System.unique_integer([:positive])}"
    entry = snapshot(:entry)

    participant =
      start_supervised!(
        {ParticipantSupervisor, snapshot: entry, entry_run: {entry.participant_id, activation}}
      )

    workers = CapabilitySupervisor.whereis(activation)

    assert {_, ^workers, :supervisor, [CapabilitySupervisor]} =
             Enum.find(Supervisor.which_children(participant), fn {_, pid, _, _} ->
               pid == workers
             end)

    sink = start_supervised!({TestAudioOutputSink, observer: self()})

    assert {:ok, gate} =
             CapabilitySupervisor.start_opening_audio_gate(activation,
               owner: self(),
               output_sink: sink,
               target_participant_id: "caller",
               connection_id: "caller-connection"
             )

    assert [{_, ^gate, :worker, _}] = Supervisor.which_children(workers)

    monitors = for pid <- [participant, workers, gate], do: {pid, Process.monitor(pid)}
    [{run, _}] = Registry.lookup(RoomRegistry, {:entry_run, activation})
    :ok = GenServer.stop(run, :normal)

    for {pid, monitor} <- monitors,
        do: assert_receive({:DOWN, ^monitor, :process, ^pid, _}, 1_000)
  end

  test "losing the opening subtree ends its Entry activation" do
    activation = "activation-#{System.unique_integer([:positive])}"
    entry = snapshot(:entry)

    start_supervised!(
      {ParticipantSupervisor, snapshot: entry, entry_run: {entry.participant_id, activation}}
    )

    [{run, _}] = Registry.lookup(RoomRegistry, {:entry_run, activation})
    monitor = Process.monitor(run)
    :ok = Supervisor.stop(CapabilitySupervisor.whereis(activation))
    assert_receive {:DOWN, ^monitor, :process, ^run, :shutdown}, 1_000
  end

  test "a human has no opening subtree" do
    participant = start_supervised!({ParticipantSupervisor, snapshot: snapshot(:human)})
    refute List.keymember?(Supervisor.which_children(participant), CapabilitySupervisor, 0)
  end

  defp snapshot(role) do
    %Snapshot{
      tenant_id: "tenant",
      room_id: "room-#{System.unique_integer([:positive])}",
      incarnation_id: "incarnation",
      participant_id: Atom.to_string(role),
      role: role,
      state: :joined,
      created_by_actor_id: "actor",
      created_by_command_id: "command"
    }
  end
end
