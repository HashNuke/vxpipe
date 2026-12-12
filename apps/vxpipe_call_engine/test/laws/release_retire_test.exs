defmodule Vxpipe.CallEngine.Laws.ReleaseRetireTest do
  @moduledoc """
  Under room_authority/, participant_lifecycle.ex:176–219,225–243 releases
  before retirement or on participant DOWN. entry.ex:268,358–361 and
  participant_transfer.ex:354–379 use these paths. participant_speech.ex:19–72
  matches one fixed participant ID and its generation for all three bindings.

  Model the ready room's monitor effects in connection_lifecycle.ex:652–675,
  startup.ex:242–251 and speech_to_speech.ex:509–525 against dispatch in
  process_down.ex:64–67,108–125. Supervisor calls and Registry are opaque.
  Assume responsive policy and represent synchronous stop by a completion DOWN.
  """
  use ExUnit.Case
  use Lynx.Case

  @moduletag :laws

  # Participant A and its recognizer V die together. Their DOWNs reach the room
  # in either order.
  def unexpected_exit(mode) do
    participant = spawn(fn -> :ok end)
    recognizer = spawn(fn -> :ok end)
    a = Process.monitor(participant)
    v = Process.monitor(recognizer)

    receive do
      {:DOWN, ^a, :process, _, _} ->
        binding =
          case mode do
            :release ->
              Process.demonitor(v, [:flush])
              nil

            :id_only ->
              v
          end

        # Participant gone. Is a binding or its DOWN still live?
        receive do
          {:DOWN, ^v, :process, _, _} -> {:after_removal, binding, :recognizer_down}
        after
          0 -> {:after_removal, binding, :none}
        end

      {:DOWN, ^v, :process, _, _} ->
        receive do
          {:DOWN, ^a, :process, _, _} -> {:recognizer_first, nil, :none}
        end
    end
  end

  def exit_released? do
    case unexpected_exit(:release) do
      {_order, nil, :none} -> true
      _stale -> false
    end
  end

  def owned_by?({_connection, owner}, owner), do: true
  def owned_by?(_binding, _owner), do: false

  def release([binding | rest], owner, :generation) do
    if owned_by?(binding, owner),
      do: release(rest, owner, :generation),
      else: [binding | release(rest, owner, :generation)]
  end

  # Pre-fix: every binding on a connection of this participant ID.
  def release([_binding | rest], owner, :id), do: release(rest, owner, :id)
  def release([], _owner, _mode), do: []

  # A teardown retained for generation 1 and the binding of generation 2 under
  # the same participant ID reach the room in either order.
  def delayed_teardown(mode) do
    room = self()
    spawn(fn -> send(room, {:bind, [{:tts, 2}, {:sts, 2}, {:line, 2}]}) end)
    spawn(fn -> send(room, {:teardown, 1}) end)

    receive do
      {:bind, binding} ->
        receive do
          {:teardown, owner} -> release(binding, owner, mode)
        end

      {:teardown, owner} ->
        bindings = release([], owner, mode)

        receive do
          {:bind, binding} -> binding ++ bindings
        end
    end
  end

  # Explicit retirement of an agent whose voice (TTS) or STS allocation the room
  # monitors. Stopping the participant ends the speech; the stop call returns
  # after the tree is gone (the completion monitor), then the room handles its
  # mailbox. Release first: demonitor with flush, then stop.
  def retire_speech(order) do
    speech =
      spawn(fn ->
        receive do
          :stop -> :ok
        end
      end)

    room_monitor = Process.monitor(speech)
    if order == :release_first, do: Process.demonitor(room_monitor, [:flush])
    completion = Process.monitor(speech)
    send(speech, :stop)

    receive do
      {:DOWN, ^completion, :process, _, _} -> :ok
    end

    if order == :stop_first, do: Process.demonitor(room_monitor)

    receive do
      {:DOWN, ^room_monitor, :process, _, _} -> :agent_unavailable
    after
      0 -> :none
    end
  end

  laws "release before retire" do
    law(speech_release_first,
      expects: retire_speech(:release_first) == :none,
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «speech_release_first:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(speech_stop_first_dispatches,
      reaches: retire_speech(:stop_first) == :agent_unavailable,
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.reachable_of_witness
        (Lynx.apply «speech_stop_first_dispatches:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ _ => 0) (by lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(exit_releases_binding,
      expects: exit_released?(),
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «exit_releases_binding:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(exit_without_release_retains,
      reaches: unexpected_exit(:id_only) != {:after_removal, nil, :none},
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.reachable_of_witness
        (Lynx.apply «exit_without_release_retains:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ _ => 0) (by lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(teardown_keeps_current,
      expects: delayed_teardown(:generation) == [{:tts, 2}, {:sts, 2}, {:line, 2}],
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «teardown_keeps_current:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(id_teardown_clears_current,
      reaches: delayed_teardown(:id) == [],
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.reachable_of_witness
        (Lynx.apply «id_teardown_clears_current:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ _ => 0) (by lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )
  end
end
