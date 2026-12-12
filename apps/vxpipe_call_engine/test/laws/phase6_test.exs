defmodule Vxpipe.CallEngine.Laws.Phase6Test do
  @moduledoc """
  One serialized room, valid candidate and two destination generations.
  Under room_authority/participant_transfer/, human_destination_preparer.ex:28–86
  orders preparation, human_handoff.ex:394–442,466–492 gates the commit,
  human_committer.ex:81–111 commits and cleanup.ex:28–54 discards. See also
  room_authority/participant_lifecycle.ex:97–162. Snapshot visibility follows
  room_supervisor.ex:168–182 and room_authority.ex:163–165.

  Delayed starts capture the owner in connection_speech_preparation.ex:8–30,
  room_supervisor.ex:292–339 and participant_capability_supervisor.ex:22–35,52–53.
  Attachment checks follow room_authority/connection_lifecycle.ex:372,444 and
  room_authority/speech_to_speech/events.ex:119–133. Abstract provider tasks,
  Registry and supervisor calls to ordinary results and atomic name resolution.
  """
  use ExUnit.Case
  use Lynx.Case

  @moduletag :laws

  # Fixed tenant, room and participant. A slot contains a generation.
  # The room serializes handoff results and snapshot reads.
  def snapshot(slot, committed) do
    if slot == committed, do: slot, else: nil
  end

  def prepare(:plan_error), do: {nil, nil}
  def prepare(:owner_error), do: {nil, nil}

  def prepare(outcome) do
    registered = :a

    case voice_and_leg(registered, outcome) do
      {:ok, voice} -> {registered, voice}
      {:error, voice} -> discard(registered, {registered, voice})
    end
  end

  def voice_and_leg(_, :voice_error), do: {:error, nil}

  def voice_and_leg(registered, result) do
    voice = {:tts, registered}

    case result do
      :readiness_error -> {:error, voice}
      :dial_error -> {:error, voice}
      :ready -> {:ok, voice}
    end
  end

  def discard(expected, {expected, _voice}), do: {nil, nil}
  def discard(_, current), do: current

  def accept({:preparing, nil, n}, current, prepared) when current == prepared,
    do: {:releasing, current, n + 1}

  def accept(state, _, _), do: state

  def human do
    {slot, {:tts, owner}} = prepare(:ready)
    initial = {:preparing, nil, 0}
    room = self()
    spawn(fn -> send(room, {:prepare, slot}) end)
    before_commit = snapshot(slot, nil)

    prepared =
      receive do
        {:prepare, generation} -> generation
      end

    accepted = accept(initial, slot, prepared)
    {_, committed, count} = accept(accepted, slot, prepared)
    # A dies, B reuses the same key before A's delayed result arrives.
    stale = accept(initial, :b, prepared)

    {owner, before_commit, snapshot(slot, committed), count, snapshot(:b, committed),
     stale == initial}
  end

  def failure?(outcome) do
    caller = self()
    spawn(fn -> send(caller, prepare(outcome)) end)

    receive do
      {nil, nil} -> discard(:a, {:b, {:tts, :b}}) == {:b, {:tts, :b}}
      _ -> false
    end
  end

  # No preparation reached the room. Cleanup.discard_destination/1
  # formerly had only the ID. It looks up B on a delayed cancel for A.
  def cancel(mode) do
    destination = self()
    spawn(fn -> send(destination, {:cancel, :a}) end)
    current = :b

    receive do
      {:cancel, expected} ->
        if mode == :id or expected == current, do: nil, else: current
    end
  end

  laws "destination" do
    law(owner_failure,
      expects: failure?(:owner_error),
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «owner_failure:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(single_commit,
      expects: human() == {:a, nil, :a, 1, nil, true},
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «single_commit:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(plan_failure,
      expects: failure?(:plan_error),
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «plan_failure:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(voice_failure,
      expects: failure?(:voice_error),
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «voice_failure:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(readiness_failure,
      expects: failure?(:readiness_error),
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «readiness_failure:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(dial_failure,
      expects: failure?(:dial_error),
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «dial_failure:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(late_cancel,
      reaches: cancel(:id) == nil,
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.reachable_of_witness
        (Lynx.apply «late_cancel:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ _ => 0) (by lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(guarded_cancel,
      expects: cancel(:generation) == :b,
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «guarded_cancel:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )
  end

  def resolve({id, expected}, {id, actual}) when expected == actual, do: {:ok, actual}
  def resolve(_, _), do: :unavailable

  def delayed_start(mode) do
    room = self()
    spawn(fn -> send(room, {:start, {:human, :a}}) end)
    current = {:human, :b}

    receive do
      {:start, ticket} ->
        case mode do
          :id -> {:ok, :b}
          :generation -> resolve(ticket, current)
        end
    end
  end

  # A connection can detach and reattach with the same subscriber and ID.
  # An STS failure event formerly checked activation, id and PID only.
  def failure_event(mode) do
    caller = self()
    old = {:activation, :line, caller, 1}
    spawn(fn -> send(caller, old) end)
    current = {:activation, :line, caller, 2}

    receive do
      {activation, id, source, generation} ->
        case current do
          {^activation, ^id, ^source, latest} ->
            if mode == :pid or generation == latest, do: :fail, else: :ignore

          _ ->
            :ignore
        end
    end
  end

  laws "identity" do
    law(generation_rejects,
      expects: delayed_start(:generation) == :unavailable,
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «generation_rejects:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(id_redirects,
      reaches: delayed_start(:id) == {:ok, :b},
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.reachable_of_witness
        (Lynx.apply «id_redirects:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ _ => 0) (by lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(stale_line,
      reaches: failure_event(:pid) == :fail,
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.reachable_of_witness
        (Lynx.apply «stale_line:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ _ => 0) (by lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(new_line_safe,
      expects: failure_event(:generation) == :ignore,
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «new_line_safe:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )
  end
end
