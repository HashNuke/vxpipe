defmodule Vxpipe.Gateway.AudioQuality.Playout do
  @moduledoc """
  Observes the existing direct output pacer without adding playback timers.
  A gap starts only when a played frame expires during an unfinished turn
  with no playable successor. Count complete 20 ms frames on recovery.
  Finish, clear, interruption and shutdown discard unconfirmed gaps.
  """
  alias Vxpipe.Gateway.AudioQuality.Observer

  def new(options) do
    with profile when not is_nil(profile) <- Keyword.get(options, :quality_profile),
         identity = Map.new(options),
         observer when not is_nil(observer) <-
           Observer.start(
             identity,
             identity.connection_id,
             profile,
             :playout,
             Keyword.get(options, :quality_options, [])
           ) do
      %{
        observer: observer,
        empty_since: nil,
        clock: Keyword.get(options, :clock, fn -> System.monotonic_time(:millisecond) end)
      }
    end
  end

  def empty(%{empty_since: nil} = state), do: %{state | empty_since: state.clock.()}
  def empty(state), do: state

  def reset(nil), do: nil
  def reset(state), do: %{state | empty_since: nil}

  def renegotiate(nil), do: nil

  def renegotiate(state) do
    Observer.renegotiate(state.observer)
    reset(state)
  end

  def frame(nil, _, _), do: nil

  def frame(state, %{origin: :room}, _), do: reset(state)
  def frame(state, %{audio_scope: :mixed}, _), do: reset(state)

  def frame(state, _, finishing?) do
    now = state.clock.()
    Observer.playout(state.observer, missing_ms(state.empty_since, now, finishing?), now)
    reset(state)
  end

  @doc false
  def missing_ms(nil, _, _), do: 0
  def missing_ms(_, _, true), do: 0
  def missing_ms(start, now, false) when now >= start + 20, do: div(now - start, 20) * 20
  def missing_ms(_, _, _), do: 0
end
