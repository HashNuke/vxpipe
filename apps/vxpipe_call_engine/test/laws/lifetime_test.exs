defmodule Vxpipe.CallEngine.Laws.LifetimeTest do
  @moduledoc """
  One temporary tree per run. Owner selection under room_authority/ follows
  startup.ex:176–230 and participant_transfer/human_destination_preparer.ex:59–79
  for TTS, participant_transfer/private_speech.ex:48–71,125–155 and
  room_supervisor.ex:292–303 (library root) for STT, and speech_to_speech/allocation.ex:23–30,73–80
  for STS. The three roles have distinct IDs.

  Collapse the participant and trapping capability supervisor into one process
  because DynamicSupervisor cannot translate. Reverse shutdown follows
  participant_supervisor.ex:116–133 and participant_capability_supervisor.ex:22–35.
  Parent-only stops abstract Registry and Supervisor.stop at the latter's
  :111,169,223–233. Participant-first DOWN follows room_authority/process_down.ex:108–125,
  room_authority/participant_lifecycle.ex:225–243 and room_authority/connection_lifecycle.ex:652–675.
  """
  use ExUnit.Case
  use Lynx.Case

  @moduletag :laws

  def owner(:tts, voice, _, _), do: voice
  def owner(:stt, _, listener, _), do: listener
  def owner(:sts, _, _, agent), do: agent

  # One arbitrary temporary tree. Retirement synchronously drains capabilities
  # before activation. Tree exit is observed by the trapping parent.
  def supervisor(caller, id) do
    Process.flag(:trap_exit, true)

    tree =
      spawn_link(fn ->
        receive do
          :stop -> exit(:shutdown)
          :crash -> exit(:error)
        end
      end)

    send(caller, {:tree, id, tree})

    receive do
      {:EXIT, ^tree, :error} ->
        send(caller, :participant_alive)

        receive do
          :retire -> :ok
        end

      :retire ->
        send(tree, :stop)

        receive do
          {:EXIT, ^tree, :shutdown} -> :ok
        end
    end

    send(caller, :activation_stop)
  end

  def lifetime(kind, action) do
    caller = self()
    id = owner(kind, :speaker, :human, :agent)
    participant = spawn(fn -> supervisor(caller, id) end)

    {registered, tree} =
      receive do
        {:tree, key, pid} -> {key, pid}
      end

    if action == :crash do
      send(tree, :crash)

      receive do
        :participant_alive -> :ok
      end
    end

    send(participant, :retire)

    receive do
      :activation_stop -> :ok
    end

    ref = Process.monitor(tree)

    receive do
      {:DOWN, ^ref, :process, ^tree, reason} -> {registered, reason}
    end
  end

  laws "supervision" do
    law(tts_lifetime,
      expects: lifetime(:tts, :retire) == {:speaker, :noproc},
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «tts_lifetime:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(stt_lifetime,
      expects: lifetime(:stt, :retire) == {:human, :noproc},
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «stt_lifetime:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(sts_lifetime,
      expects: lifetime(:sts, :retire) == {:agent, :noproc},
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «sts_lifetime:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(isolated_crash,
      expects: lifetime(:tts, :crash) == {:speaker, :noproc},
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «isolated_crash:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )
  end

  def target(nil, capability, :fallback), do: capability
  def target(parent, _, _), do: parent
  def stop(nil, active), do: active
  def stop(child, child), do: nil
  def stop(_, active), do: active

  def missing_parent(mode) do
    room = self()
    spawn(fn -> send(room, {:stop, :direct_child}) end)

    receive do
      {:stop, pid} -> stop(target(nil, pid, mode), :direct_child)
    end
  end

  def replaced_tree do
    caller = self()
    spawn(fn -> send(caller, {:retired, :old}) end)
    active = stop(target(:old, :worker, :parent), :old)
    nil = stop(:old, active)
    replacement = :new

    receive do
      {:retired, stale} -> stop(stale, replacement)
    end
  end

  laws "stop" do
    law(fallback_kills,
      reaches: missing_parent(:fallback) == nil,
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.reachable_of_witness
        (Lynx.apply «fallback_kills:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ _ => 0) (by lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(no_fallback,
      expects: missing_parent(:parent) == :direct_child,
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «no_fallback:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(stale_stop,
      expects: replaced_tree() == :new,
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «stale_stop:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )
  end

  # An unexpected participant DOWN can be dispatched before child DOWN.
  # The room's participant map and its connection monitors are independent.
  def remove(mode) do
    parent =
      spawn(fn ->
        receive do
          :die -> exit(:killed)
        end
      end)

    ref = Process.monitor(parent)

    child =
      spawn(fn ->
        receive do
          :die -> exit(:shutdown)
        end
      end)

    speech = Process.monitor(child)
    send(parent, :die)
    send(child, :die)

    receive do
      {:DOWN, ^ref, _, _, _} -> :ok
    end

    binding =
      if mode == :release do
        Process.demonitor(speech, [:flush])
        nil
      else
        speech
      end

    receive do
      {:DOWN, ^speech, _, _, _} -> :pending_down
    after
      0 -> if binding == nil, do: :clean, else: :retained
    end
  end

  laws "unexpected death" do
    law(retained_binding,
      reaches: remove(:without_release) != :clean,
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.reachable_of_witness
        (Lynx.apply «retained_binding:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ _ => 0) (by lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(release_on_down,
      expects: remove(:release) == :clean,
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «release_on_down:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )
  end
end
