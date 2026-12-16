defmodule Vxpipe.CallEngine.Speech.InputSignal do
  @moduledoc """
  Short guard for unclassified microphone signal before an engine input.
  Never used for transfers, caller identification, or socket resumption.
  """

  def track(state) do
    now = System.monotonic_time(:millisecond)

    started =
      if state.signal_at && now - state.signal_at < 1_000,
        do: state.signal_started_at,
        else: now

    %{state | signal_at: now, signal_started_at: started}
  end

  def ready?(%{signal_at: nil}), do: true

  def ready?(state) do
    now = System.monotonic_time(:millisecond)
    elapsed?(now - state.signal_at, now - state.signal_started_at)
  end

  # This guard is only for signal with no VAD onset. Continuous background
  # noise must not hold the conversation indefinitely.
  @doc false
  def elapsed?(gap, window), do: gap >= 1_000 or window >= 3_000

  # About -50 dBFS peak. Continuous low-level telephony comfort noise
  # must not extend the guard indefinitely. Server speech events still win.
  def quiet?(<<>>), do: true

  def quiet?(<<sample::little-signed-16, rest::binary>>) when sample in -103..103,
    do: quiet?(rest)

  def quiet?(_), do: false
end
