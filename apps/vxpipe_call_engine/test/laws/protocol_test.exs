defmodule Vxpipe.CallEngine.Laws.ProtocolTest do
  @moduledoc """
  Model OTP boundaries that depend on ETS, DynamicSupervisor and Supervisor.stop.
  One slot in participant_supervisor.ex:60–93 represents unique registration.
  PID equality stands for generation equality. A marker can precede shutdown
  (room_participant_supervisor.ex:69–96, room_transfer_supervisor.ex:90–108).
  Temporary removal and repeated stop mirror participant_capability_supervisor.ex:22–35,226–233.

  The ordinary TTS handler in room_authority/process_down.ex:64–67 competes
  with release in room_authority/startup.ex:242–251. A second monitor stands
  for synchronous completion. The independent watcher models the responsive
  policy call in room_authority/connection_lifecycle.ex:652–670,699–707 and
  media_policy/authority.ex:119–122,229–231,343–373,444–454. It observes loss,
  without modeling group recovery or a failed call.
  """
  use ExUnit.Case
  use Lynx.Case

  @moduletag :laws

  def speech do
    spawn(fn ->
      receive do
        :shutdown -> exit(:shutdown)
      end
    end)
  end

  def cleanup(order) do
    child = speech()
    room = Process.monitor(child)
    barrier = Process.monitor(child)

    if order == :release_first do
      Process.demonitor(room, [:flush])
    end

    send(child, :shutdown)

    receive do
      {:DOWN, ^barrier, :process, ^child, _} -> :ok
    end

    if order == :flush_in_callback do
      Process.demonitor(room, [:flush])
    end

    receive do
      {:DOWN, ^room, :process, _, _} -> :agent_unavailable
    after
      0 -> :quiet
    end
  end

  laws "cleanup" do
    law(released,
      expects: cleanup(:release_first) == :quiet,
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «released:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(late,
      reaches: cleanup(:late) == :agent_unavailable,
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.reachable_of_witness
        (Lynx.apply «late:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ _ => 0) (by lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(flushed,
      expects: cleanup(:flush_in_callback) == :quiet,
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «flushed:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )
  end

  # The registry slot is local to the serialized registrar. A successful
  # replacement requires observing DOWN for the previous occupant.
  def register(nil, pid), do: {:ok, pid}
  def register(current, _), do: {:busy, current}

  def reuse(origin) do
    old = speech()
    {:ok, slot} = register(nil, old)
    ref = Process.monitor(old)
    send(old, :shutdown)
    {:busy, ^old} = register(slot, self())

    empty =
      receive do
        {:DOWN, ^ref, :process, ^old, _} -> nil
      end

    fresh = speech()
    {:ok, current} = register(empty, fresh)
    requester = if origin == :fresh, do: fresh, else: old
    # ID routes to current. PID lookup also checks the generation.
    by_pid = if requester == current, do: current, else: nil
    send(current, :shutdown)
    {current == requester, by_pid, current == old}
  end

  laws "reuse" do
    law(fresh_owner,
      expects: match?({true, pid, false} when is_pid(pid), reuse(:fresh)),
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «fresh_owner:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(stale_request,
      reaches: reuse(:old) == {false, nil, false},
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.reachable_of_witness
        (Lynx.apply «stale_request:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ _ => 0) (by lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )
  end

  def temporary_parent(caller) do
    Process.flag(:trap_exit, true)

    tree =
      spawn_link(fn ->
        receive do
          :shutdown -> exit(:shutdown)
        end
      end)

    send(caller, {:started, tree})
    active = [{tree, :temporary}]

    children =
      receive do
        {:EXIT, ^tree, _} ->
          case active do
            [{^tree, :temporary} | rest] -> rest
          end
      end

    receive do
      :children -> send(caller, {:children, children})
    end
  end

  def stop_once(tree) do
    ref = Process.monitor(tree)
    send(tree, :shutdown)

    receive do
      {:DOWN, ^ref, :process, ^tree, :shutdown} -> :ok
      {:DOWN, ^ref, :process, ^tree, :noproc} -> :ok
    end
  end

  def stop_twice? do
    caller = self()
    parent = spawn(fn -> temporary_parent(caller) end)

    tree =
      receive do
        {:started, pid} -> pid
      end

    :ok = stop_once(tree)
    :ok = stop_once(tree)
    send(parent, :children)

    receive do
      {:children, []} -> :ok
    end

    receive do
      _ -> false
    after
      0 -> true
    end
  end

  laws "temporary" do
    law(clean_stop,
      expects: stop_twice?(),
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «clean_stop:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )
  end

  def watch(caller, child) do
    ref = Process.monitor(child)
    send(caller, :ready)

    receive do
      {:DOWN, ^ref, :process, _, _} ->
        send(caller, :enforcer_down)

      :release ->
        Process.demonitor(ref, [:flush])
        send(caller, :released)
    end
  end

  def independent_policy(order) do
    caller = self()
    child = speech()
    watcher = spawn(fn -> watch(caller, child) end)
    ref = Process.monitor(child)

    receive do
      :ready -> :ok
    end

    if order == :late do
      send(child, :shutdown)

      receive do
        {:DOWN, ^ref, :process, _, _} -> :ok
      end
    end

    send(watcher, :release)

    result =
      receive do
        :released -> :ok
        :enforcer_down -> :failure
      end

    if order == :early do
      Process.demonitor(ref, [:flush])
      send(child, :shutdown)
    end

    result
  end

  laws "policy" do
    law(acknowledged,
      expects: independent_policy(:early) == :ok,
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «acknowledged:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(policy_race,
      reaches: independent_policy(:late) == :failure,
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.reachable_of_witness
        (Lynx.apply «policy_race:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ _ => 0) (by lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )
  end

  # A separate worker marks retirement before termination reaches the
  # capability supervisor. An already authorized request can still run.
  def during_retirement do
    caller = self()

    slot =
      spawn(fn ->
        receive do
          :start -> send(caller, :started)
          :shutdown -> send(caller, :gone)
        end
      end)

    spawn(fn ->
      send(caller, :marked)
      send(slot, :shutdown)
    end)

    receive do
      :marked -> send(slot, :start)
    end

    receive do
      result -> result
    end
  end

  laws "retiring" do
    law(marked_but_live,
      reaches: during_retirement() == :started,
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.reachable_of_witness
        (Lynx.apply «marked_but_live:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ _ => 0) (by lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )
  end
end
