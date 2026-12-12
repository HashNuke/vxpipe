defmodule Vxpipe.CallEngine.Laws.TransferTest do
  @moduledoc """
  Paths below are under room_authority/. Model one live STS source and a
  committed transfer in participant_transfer/retiring_speech_source.ex:8–53,
  speech_to_speech/events.ex:97–114 and participant_transfer.ex:354–379.
  Assume the new origin is eligible in speech_to_speech/origin_recovery.ex:37–80.
  Use the actual capability guard in speech_to_speech/evidence.ex:9–13.
  Missing-owner failure follows speech_to_speech.ex:594–624 and
  speech_to_speech/events.ex:119–133 with the current attachment.

  The private listener in participant_transfer/private_speech.ex:48–71,125–155
  survives promotion in participant_transfer/human_committer.ex:94–105 and
  connection_lifecycle.ex:98–150. Failure in participant_transfer/human_handoff.ex:611–629
  releases before discard. See connection_lifecycle.ex:652–670,699–707 and
  participant_speech.ex:31–44. Abstract Registry, supervision, recording and
  GenServer calls to their outcomes, assuming responsive policy and bridge.
  """
  use ExUnit.Case
  use Lynx.Case

  alias Vxpipe.CallEngine.RoomAuthority.SpeechToSpeech.Evidence
  alias Vxpipe.CallEngine.RoomAuthority.State

  @moduletag :laws
  @room struct(State)

  def finish({bridge, id, owner}, {bridge, id, :ok}), do: {:retire, owner}
  def finish(pending, _), do: pending

  def tool_transfer? do
    room = self()

    source =
      spawn(fn ->
        receive do
          :complete -> send(room, {:bridge, :call, :ok})
        end

        receive do
          :retire -> exit(:shutdown)
        end
      end)

    ref = Process.monitor(source)
    pending = {:bridge, :call, :agent_a}
    ^pending = finish(pending, {:previous, :call, :ok})
    ^pending = finish(pending, {:bridge, :previous, :ok})
    ^pending = finish(pending, {:bridge, :call, :error})
    send(source, :complete)

    receive do
      {:DOWN, ^ref, _, _, _} ->
        false

      ack ->
        {:retire, :agent_a} = finish(pending, ack)
        send(source, :retire)

        receive do
          {:DOWN, ^ref, _, _, :shutdown} -> true
        end
    end
  end

  def origin({agent, current} = binding, candidate, next) do
    # Only the struct tag and capability PID are inspected by current?/2.
    state = %{@room | speech_to_speech_capability: %{pid: current}}
    if Evidence.current?(state, candidate), do: {agent, next}, else: binding
  end

  def recovered? do
    old = self()
    fresh = spawn(fn -> :ok end)
    send(self(), {:origin_changed, old})
    replacement = origin({:agent, old}, old, fresh)

    receive do
      {:origin_changed, retired} -> origin(replacement, retired, old) == {:agent, fresh}
    end
  end

  def start(nil, activation, line, source) do
    send(self(), {:failed, activation, line, source})

    receive do
      {:failed, ^activation, ^line, ^source} -> :startup_unavailable
    end
  end

  laws "STS" do
    law(ack_required,
      expects: tool_transfer?(),
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «ack_required:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(origin_replacement,
      expects: recovered?(),
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «origin_replacement:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(missing_owner,
      expects: start(nil, :activation, :line, self()) == :startup_unavailable,
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «missing_owner:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )
  end

  # The connection contains its attempt, admission and bound recognizer.
  def promote({attempt, :private, stt}, attempt), do: {nil, :main, stt}
  def promote(connection, _), do: connection

  def discard({attempt, :private, _}, attempt), do: nil
  def discard(connection, _), do: connection

  def private_stt(outcome) do
    caller = {nil, :main, {:caller, :original}}
    private = {:attempt, :private, {:staff, :recognizer}}
    room = self()
    spawn(fn -> send(room, {:result, :attempt, outcome}) end)

    receive do
      {:result, attempt, :commit} ->
        connection = promote(private, attempt)
        {discard(caller, attempt), discard(connection, attempt)}

      {:result, attempt, :failed} ->
        {discard(caller, attempt), discard(private, attempt)}
    end
  end

  def retry do
    send(self(), {:discard, :old})
    next = {:fresh, :private, {:staff, :replacement}}

    receive do
      {:discard, stale} -> discard(next, stale)
    end
  end

  laws "STT" do
    law(promote_same,
      expects:
        private_stt(:commit) ==
          {{nil, :main, {:caller, :original}}, {nil, :main, {:staff, :recognizer}}},
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «promote_same:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(fail_private,
      expects: private_stt(:failed) == {{nil, :main, {:caller, :original}}, nil},
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «fail_private:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(stale_attempt,
      expects: retry() == {:fresh, :private, {:staff, :replacement}},
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «stale_attempt:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )
  end

  def teardown(mode) do
    prior = {:staff, 1}
    room = self()
    spawn(fn -> send(room, {:teardown, prior}) end)
    replacement = {:staff, 2}

    receive do
      {:teardown, {id, generation}} ->
        case replacement do
          {^id, current} when mode == :id or generation == current -> :cleared
          _ -> :intact
        end
    end
  end

  def release_private? do
    # The policy call must return before shutdown, so the watcher sees both
    # monitors released even if retirement triggers immediate child loss.
    caller = self()

    watcher =
      spawn(fn ->
        receive do
          {:release, :desk, [:voice, :ingress]} -> send(caller, :released)
          :down -> send(caller, :lost)
        end
      end)

    private = {:attempt, :private, {:staff, :recognizer}}
    main = {nil, :main, {:caller, :original}}
    send(watcher, {:release, :desk, [:voice, :ingress]})

    receive do
      :released ->
        nil = discard(private, :attempt)
        send(watcher, :down)
        discard(main, :attempt) == main

      :lost ->
        false
    end
  end

  laws "retirement scope" do
    law(old_teardown,
      reaches: teardown(:id) == :cleared,
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.reachable_of_witness
        (Lynx.apply «old_teardown:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ _ => 0) (by lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(guarded_teardown,
      expects: teardown(:generation) == :intact,
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «guarded_teardown:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(release_private_first,
      expects: release_private?(),
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «release_private_first:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )
  end
end
