defmodule Vxpipe.CallEngine.Laws.DelayedWorkTest do
  @moduledoc """
  room_authority/participant_transfer.ex:108–111 reserves the generation used in
  participant_transfer/destination_preparer.ex:78–84 and human_destination_preparer.ex:59–65.
  Under room_authority/participant_transfer/, human_handoff.ex:697–708 and
  cleanup.ex:40–54 discard that name even when no preparation arrived.
  Assume synchronous worker termination and atomic Registry lookup (ETS).

  For one activation, line and subscriber with no STS allocation, model
  room_authority/connection_lifecycle.ex:372,444, room_authority/speech_to_speech.ex:612–624
  and room_authority/speech_to_speech/events.ex:119–133. Two tokens represent
  distinct attachments. Abstract the startup reply and supervisor effects to
  whether the room reports failure.
  """
  use ExUnit.Case
  use Lynx.Case

  @moduletag :laws

  def find([{name, holder} | _], name), do: holder
  def find([_ | rest], name), do: find(rest, name)
  def find([], _), do: nil

  # The room observes the worker's exit (terminate is synchronous) and then
  # discards the attempt's reserved name. Another attempt's registration under
  # its own generation may arrive at any point.
  def events(_ref, _names, stopped, 0), do: stopped

  def events(ref, names, stopped, remaining) do
    receive do
      {:register, name, holder} ->
        events(ref, [{name, holder} | names], stopped, remaining - 1)

      {:DOWN, ^ref, :process, _, _} ->
        events(ref, names, find(names, {:p, 1}), remaining - 1)
    end
  end

  def cancellation(registers?) do
    room = self()

    worker =
      spawn(fn ->
        if registers?, do: send(room, {:register, {:p, 1}, :attempt})
        :ok
      end)

    ref = Process.monitor(worker)
    spawn(fn -> send(room, {:register, {:p, 2}, :other}) end)
    events(ref, [], nil, if(registers?, do: 3, else: 2))
  end

  def cancellation_fenced? do
    cancellation(true) == :attempt and cancellation(false) == nil
  end

  # Events.handle({:vxpipe_sts_start_failed, activation, id, token}, state).
  def handle_failure?(token, current, :token), do: token == current
  def handle_failure?(_token, _current, :subscriber), do: true

  def start_failure(mode) do
    room = self()
    spawn(fn -> send(room, :reattach) end)
    send(room, {:failed, :first})

    receive do
      :reattach ->
        receive do
          {:failed, token} -> {:reattached, handle_failure?(token, :second, mode)}
        end

      {:failed, token} ->
        reported = handle_failure?(token, :first, mode)

        receive do
          :reattach -> {:before, reported}
        end
    end
  end

  def failure_fenced? do
    case start_failure(:token) do
      {:reattached, reported} -> not reported
      {:before, reported} -> reported
    end
  end

  laws "delayed work" do
    law(cancel_own_generation,
      expects: cancellation_fenced?(),
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «cancel_own_generation:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(attachment_token,
      expects: failure_fenced?(),
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.concurrent_of_check
        (Lynx.apply «attachment_token:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ => by lynx_counterexample; lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )

    law(subscriber_match_reports_stale,
      reaches: start_failure(:subscriber) == {:reattached, true},
      proof: ~LEAN"""
      refine ⟨8, fun depth deep => ?_⟩
      obtain ⟨depth, rfl⟩ := Nat.exists_eq_add_of_le' deep
      exact Lynx.reachable_of_witness
        (Lynx.apply «subscriber_match_reports_stale:ensures/0» Erlang.program.fun_table (depth + 8))
        Lynx.Outcome.isTrue 96
        (fun _ _ => 0) (by lynx_kernel)
        fun _ => Lynx.Outcome.eq_of_isTrue
      """
    )
  end
end
