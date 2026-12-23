defmodule Vxpipe.Gateway.Media.HandoffGateTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.EntryHandoff
  alias Vxpipe.Gateway.Media.HandoffGate

  test "a released Entry primary hands its closed caller gate to its own backup once" do
    primary = attempt(:opening_completed, 10)
    backup = attempt(:primary_failed, 11)
    state = %{attach_command: %{incarnation_id: "room"}}
    assert {:ok, held} = HandoffGate.control(:hold, primary, self(), state)
    assert {:ok, next} = HandoffGate.control(:hold, backup, self(), held)
    assert %{held?: true, scope: ^backup} = next.handoff_gate
    assert next.handoff_gate.monitor == held.handoff_gate.monitor
    assert {:ok, ^next} = HandoffGate.control(:hold, backup, self(), next)
    assert {:error, :stale_handoff} = HandoffGate.control(:hold, primary, self(), next)

    assert {:error, :stale_handoff} =
             HandoffGate.control(:hold, attempt(:primary_failed, 12), self(), next)
  end

  test "ordinary, stale and unrelated phases cannot take over a closed caller gate" do
    state = %{attach_command: %{incarnation_id: "room"}}
    assert {:ok, held} = HandoffGate.control(:hold, attempt(:key_wait_elapsed, 20), self(), state)

    for other <- [
          attempt(:primary_failed, 19),
          attempt(:primary_failed, 21, correlation: "another"),
          attempt(:primary_failed, 21, activation: "another"),
          attempt(:primary_failed, 21, authority: Process.whereis(:init)),
          attempt(:opening_completed, 21),
          attempt(:model, 21)
        ] do
      assert {:error, :stale_handoff} = HandoffGate.control(:hold, other, self(), held)
    end
  end

  test "a failed native route cannot be retried as a temporary clearance" do
    alias Vxpipe.Gateway.Media.RoomAudioEgress.OutputGate

    assert OutputGate.readiness_error(:failed) == {:error, :output_unavailable}
    assert OutputGate.readiness_error(:preparing) == {:error, :output_not_ready}
    refute HandoffGate.retry?(:output_unavailable, 1, 1000)
  end

  test "an expired hold never contacts the connection" do
    scope = %{deadline_ms: System.monotonic_time(:millisecond)}
    assert {:error, :deadline_elapsed} = HandoffGate.hold(%{instance: self()}, scope)
  end

  test "only the same route may return to preparing during hold revalidation" do
    alias Vxpipe.Gateway.Media.RoomAudioEgress.OutputGate

    assert :ok = OutputGate.route_status(:same, {:ok, :same, :ready})
    assert {:error, :output_not_ready} = OutputGate.route_status(:same, {:ok, :same, :preparing})
    assert {:error, :output_unavailable} = OutputGate.route_status(:same, {:ok, :same, :failed})

    assert {:error, :stale_output_binding} =
             OutputGate.route_status(:same, {:ok, :other, :preparing})
  end

  test "a late connection acknowledgement cannot start an output hold" do
    owner = self()

    connection =
      start_supervised!(
        {Task,
         fn ->
           receive do
             {:"$gen_call", from, {:vxpipe_handoff_gate, :hold, scope}} ->
               send(owner, :requested)
               Process.send_after(self(), :ack, scope.deadline_ms + 1, abs: true)

               receive do
                 :ack -> GenServer.reply(from, :ok)
               end
           end
         end}
      )

    output =
      start_supervised!(
        {Task,
         fn ->
           receive do
             {:"$gen_call", from, {:vxpipe_audio_output_hold, 2}} ->
               send(owner, :output_held)
               GenServer.reply(from, :ok)
           end
         end},
        id: :output
      )

    binding = %{
      instance: connection,
      attachment: %{admission: :transfer_preparation},
      output: output
    }

    scope = %{generation: 2, deadline_ms: System.monotonic_time(:millisecond) + 100}
    assert {:error, :deadline_elapsed} = HandoffGate.hold(binding, scope)
    assert_received :requested
    refute_received :output_held
  end

  defp attempt(reason, generation, opts \\ []) do
    worker = self()
    deadline = System.monotonic_time(:millisecond) + 10_000

    trigger =
      if reason == :model,
        do: :model,
        else: %EntryHandoff{
          attempt: make_ref(),
          reason: reason,
          activation_id: Keyword.get(opts, :activation, "activation")
        }

    id = "attempt-#{generation}"

    phase = %{
      authority: Keyword.get(opts, :authority, worker),
      incarnation_id: "room",
      attempt_id: id,
      deadline_ms: deadline,
      preparer: %Task{pid: worker, owner: worker, ref: make_ref(), mfa: {Task, :await, 1}},
      audience_request: %{
        trigger: trigger,
        correlation_id: Keyword.get(opts, :correlation, "turn")
      }
    }

    owner = start_supervised!({Task, fn -> serve(phase) end}, id: make_ref())
    %{owner: owner, attempt_id: id, generation: generation, deadline_ms: deadline}
  end

  defp serve(phase) do
    receive do
      {:vxpipe_transfer_phase, _, reply, :scope} ->
        send(reply, {reply, {:ok, phase}})
        serve(phase)
    end
  end
end
