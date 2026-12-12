defmodule Vxpipe.CallEngine.Laws.StopTreeTest do
  @moduledoc """
  participant_capability_supervisor.ex:22–35,111,169,223–233 starts temporary
  trees and stops only the parent. Registry parent records are read in
  capability/text_to_speech/tree.ex:31–36, capability/speech_to_speech/tree.ex:34–39
  and capability/speech_to_text/connection_tree.ex:43–48.

  ETS and Supervisor.stop cannot be translated. Model a trapping parent,
  a fixed parent record and a synchronous unlinked stop including noproc.
  The fallback variant models the removed direct-child stop.
  """
  use ExUnit.Case
  use Lynx.Case

  @moduletag :laws

  def remove([{pid, :temporary} | rest], pid), do: rest
  def remove([child | rest], pid), do: [child | remove(rest, pid)]
  def remove([], _pid), do: []

  # The trapping capability supervisor removes temporary children on EXIT.
  def capabilities(children) do
    receive do
      {:EXIT, pid, _} -> capabilities(remove(children, pid))
      {:children, from} -> send(from, {:children, children})
    end
  end

  def child do
    receive do
      :shutdown -> exit(:shutdown)
      {:ping, from} -> send(from, {:pong, self()})
    end
  end

  def start(caller) do
    Process.flag(:trap_exit, true)
    tree = spawn_link(fn -> child() end)
    unrelated = spawn_link(fn -> child() end)
    send(caller, {:started, tree, unrelated})
    capabilities([{tree, :temporary}, {unrelated, :temporary}])
  end

  # Supervisor.stop/2 with :noproc normalized to :ok.
  def stop_tree(nil), do: :ok

  def stop_tree(tree) do
    ref = Process.monitor(tree)
    send(tree, :shutdown)

    receive do
      {:DOWN, ^ref, :process, ^tree, :shutdown} -> :ok
      {:DOWN, ^ref, :process, ^tree, :noproc} -> :ok
    end
  end

  # Tree.parent/1: only a tree's own capability has a parent record.
  def parent(capability, {capability, tree}), do: tree
  def parent(_capability, _record), do: nil

  def target(capability, record, :fixed), do: parent(capability, record)

  def target(capability, record, :fallback) do
    case parent(capability, record) do
      nil -> capability
      tree -> tree
    end
  end

  def scenario(mode) do
    caller = self()
    supervisor = spawn(fn -> start(caller) end)

    {tree, unrelated} =
      receive do
        {:started, tree, unrelated} -> {tree, unrelated}
      end

    record = {:voice, tree}
    :ok = stop_tree(target(:voice, record, mode))
    # A capability with no parent record, such as an unrelated direct child.
    :ok = stop_tree(target(unrelated, record, mode))
    # Repeating the stop of an already stopped tree.
    :ok = stop_tree(target(:voice, record, mode))
    send(supervisor, {:children, caller})

    receive do
      {:children, children} -> {children, unrelated}
    end
  end

  def member?([{pid, :temporary} | _], pid), do: true
  def member?([_ | rest], pid), do: member?(rest, pid)
  def member?([], _pid), do: false

  # The stopped tree's EXIT and this query come from different senders, so the
  # list may still name the tree. The unrelated child must remain and answer.
  def only_tree_stops? do
    caller = self()
    {children, unrelated} = scenario(:fixed)
    send(unrelated, {:ping, caller})

    member?(children, unrelated) and
      receive do
        {:pong, ^unrelated} -> true
      end
  end

  laws "parent tree stop" do
    law(tree_stop_isolated,
      expects: only_tree_stops?(),
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «tree_stop_isolated:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(fallback_stops_unrelated,
      reaches: elem(scenario(:fallback), 0) == [],
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.reachable_of_witness
        (Lynx.apply «fallback_stops_unrelated:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ _ => 0) (by lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )
  end
end
