defmodule Vxpipe.CallEngine.Laws.OwnerGenerationTest do
  @moduledoc """
  A delayed request captures one name, resolved once to a fixed PID.
  participant_supervisor.ex:37–77,85–93 and room_participant_supervisor.ex:35–52
  assign a unique generation and claim the ID slot. Lookup for a start is in
  participant_capability_supervisor.ex:22–35,52–53. The committed owner monitor
  is in room_authority/participant_lifecycle.ex:97–129.

  Registry uses ETS and name construction reaches Application configuration.
  Model their serialized view with atomic lookup and removal on DOWN. For one
  fixed tenant, room and participant only the generation varies.
  """
  use ExUnit.Case
  use Lynx.Case

  @moduletag :laws

  def find([{name, pid} | _], name), do: pid
  def find([_ | rest], name), do: find(rest, name)
  def find([], _), do: nil

  # The room resolves a delayed operation's captured name when it handles it,
  # then acts on that PID only. Delivery to a resolved PID cannot reach another
  # process, so the safety question is which process the name resolves to.
  # The room is also the serialized registry view: unique names, atomic
  # lookup, and removal of the old holder when its monitor fires. The delayed
  # request may be handled before or after the replacement registers.
  def replace(old_name, new_name, stale_name) do
    room = self()
    old = spawn(fn -> :ok end)
    monitor = Process.monitor(old)
    spawn(fn -> send(room, {:delayed, stale_name}) end)

    receive do
      {:delayed, name} ->
        resolved = find([{old_name, old}], name)

        receive do
          {:DOWN, ^monitor, :process, _, _} -> {resolved, spawn(fn -> :ok end)}
        end

      {:DOWN, ^monitor, :process, _, _} ->
        replacement = spawn(fn -> :ok end)

        receive do
          {:delayed, name} -> {find([{new_name, replacement}], name), replacement}
        end
    end
  end

  # Fixed protocol: each generation has its own name and the delayed request
  # carries the one it was authorized against.
  def generation_fenced? do
    {resolved, replacement} = replace({:p, 1}, {:p, 2}, {:p, 1})
    resolved != replacement
  end

  # Pre-fix shape: a bare participant ID resolved later.
  def bare_redirect? do
    {resolved, replacement} = replace({:p}, {:p}, {:p})
    resolved == replacement
  end

  laws "owner generation" do
    law(stale_generation_misses,
      expects: generation_fenced?(),
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «stale_generation_misses:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(bare_id_redirects,
      reaches: bare_redirect?(),
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.reachable_of_witness
        (Lynx.apply «bare_id_redirects:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ _ => 0) (by lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )
  end
end
