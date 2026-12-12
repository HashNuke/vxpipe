defmodule Vxpipe.CallEngine.Laws.NamesTest do
  @moduledoc """
  A unique slot represents process_names/registry_adapter.ex:16–20,33–41.
  Selection mirrors its ETS match specs at :44–62 over the speech keys in
  participant_capability_supervisor.ex:235–247 and
  capability/speech_to_text/connection_tree.ex:116–123. Registry cannot translate
  through ETS. Assume atomic lookup and removal of the monitored holder.

  The competing updates isolate recipient validation as in
  room_authority/speech_to_speech/events.ex:118–131 with a fixed line and
  activation. ProcessNamesTest exercises restart and selection with real OTP.
  """
  use ExUnit.Case
  use Lynx.Case

  @moduletag :laws

  def register(nil, key, generation, holder), do: {:ok, {key, generation, holder}}
  def register(slot, _, _, _), do: {:busy, slot}

  def whereis({key, generation, pid}, key, generation), do: pid
  def whereis(_, _, _), do: nil

  def down({_, _, pid}, pid), do: nil
  def down(slot, _), do: slot

  def holder do
    spawn(fn ->
      receive do
        :retire -> :ok
        {:read, caller} -> send(caller, {:answer, self()})
      end
    end)
  end

  def restart?(key) do
    old = holder()
    {:ok, slot} = register(nil, key, 1, old)
    {:busy, ^slot} = register(slot, key, 2, self())
    ^old = whereis(slot, key, 1)
    ref = Process.monitor(old)
    send(old, :retire)

    cleared =
      receive do
        {:DOWN, ^ref, :process, pid, _} -> down(slot, pid)
      end

    nil = whereis(cleared, key, 1)
    fresh = holder()
    {:ok, replacement} = register(cleared, key, 2, fresh)
    current = down(replacement, old)
    nil = whereis(current, key, 1)
    # A stale PID cannot address the new process.
    send(old, {:read, self()})
    send(whereis(current, key, 2), {:read, self()})

    receive do
      {:answer, pid} -> pid == fresh and pid != old
    end
  end

  def selected?({:speech, t, r, p, :stt, _}, {t, r, p}), do: true
  def selected?({:speech, t, r, p, k}, {t, r, p}) when k in [:tts, :sts], do: true
  def selected?(_, _), do: false

  def selection? do
    p = {:t, :r, :p}
    send(self(), {:speech, :t, :r, :p, :stt, :line})

    receive do
      key ->
        selected?(key, p) and selected?({:speech, :t, :r, :p, :tts}, p) and
          selected?({:speech, :t, :r, :p, :sts}, p) and
          not selected?(key, {:t, :r, :other}) and not selected?(key, {:t, :other, :p}) and
          not selected?(key, {:other, :r, :p}) and
          whereis({key, 1, self()}, {:speech, :t, :r, :p, :stt, :other}, 1) == nil
    end
  end

  laws "naming" do
    law(restart_safe,
      expects: restart?({:speech, :t, :r, :p, :stt, :line}),
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «restart_safe:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(participant_scope,
      expects: selection?(),
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «participant_scope:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )
  end

  def apply_request({current, value}, expected, next) do
    if current == expected, do: {current, next}, else: {current, value}
  end

  def competing? do
    room = self()
    # Both senders address the stable alias. The old sender resolved the first
    # generation before replacement. The receiving holder checks each token.
    spawn(fn -> send(room, {:update, 1, :stale}) end)
    replacement = {2, :initial}
    spawn(fn -> send(room, {:update, 2, :valid}) end)

    first =
      receive do
        {:update, expected, next} -> apply_request(replacement, expected, next)
      end

    receive do
      {:update, expected, next} ->
        first != {2, :stale} and apply_request(first, expected, next) == {2, :valid}
    end
  end

  laws "replacement" do
    law(recipient_fence,
      expects: competing?(),
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «recipient_fence:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )
  end
end
