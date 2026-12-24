defmodule Vxpipe.CallEngine.TestDuplexClock do
  @moduledoc "Step one compiled call's offline Morse provider through real audio delivery."

  import ExUnit.Assertions

  alias Vxpipe.CallEngine.{Speech.Session, TestAudioOutputSink}
  alias Vxpipe.Providers.MorseCode.DuplexSTSSession

  @frame_ms 20

  def freeze(capability, timeout_ms) do
    provider = Session.provider(:sys.get_state(capability).session)
    # Compiled calls start in realtime. The provider ignores queued ticks in manual mode.
    :sys.replace_state(provider, &%{&1 | clock: :manual})
    reset_budget(%{capability: capability, provider: provider, timeout_ms: timeout_ms})
  end

  def reset_budget(clock) do
    Map.merge(clock, %{
      remaining_ms: clock.timeout_ms,
      deadline: System.monotonic_time(:millisecond) + clock.timeout_ms
    })
  end

  def advance_frame!(clock) do
    assert System.monotonic_time(:millisecond) < clock.deadline, "Morse reply timed out"
    assert clock.remaining_ms >= @frame_ms, "Morse reply exceeded the available audio time"
    TestAudioOutputSink.await_delivery(clock.capability)
    assert :ok = DuplexSTSSession.advance(clock.provider, @frame_ms)
    %{clock | remaining_ms: clock.remaining_ms - @frame_ms}
  end
end
