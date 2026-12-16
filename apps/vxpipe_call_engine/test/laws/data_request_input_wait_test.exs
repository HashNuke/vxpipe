defmodule Vxpipe.CallEngine.DataRequest.InputWaitLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.Capability.SpeechToSpeech.DataEvents
  alias Vxpipe.CallEngine.Media.DataGate
  @moduletag :laws

  # Messages from a single room to an activation are ordered. Only a
  # release for the current attempt may unmute the direct native input.
  laws "a previous wait cannot release the current speech gate" do
    law(initial(), expects: DataEvents.gate(nil, :one, :begin) == :one)
    law(retired(), expects: DataEvents.gate(:two, :one, :end) == :two)
    law(release(), expects: DataEvents.gate(:two, :two, :end) == nil)
    law(replace(), expects: DataEvents.gate(:one, :two, :begin) == :two)
  end

  # An onset can precede the selected recognizer. An ignored boundary
  # has no corresponding provider input and must not strand a retry.
  laws "only a closed caller input admits a new lookup" do
    law(provider(), expects: DataEvents.caller_idle?(0, 1, nil, :idle) == false)
    law(recognizer(), expects: DataEvents.caller_idle?(1, 0, nil, :idle) == false)
    law(active(), expects: DataEvents.caller_idle?(0, 0, nil, :open) == false)
    law(suppressed(), expects: DataEvents.caller_idle?(0, 0, nil, :suppressed) == true)
  end

  # Frame timestamps and the gate use the same local monotonic clock.
  laws "release cannot replay a queued or delayed microphone sample" do
    law(waiting(), expects: DataGate.held?(%{id: :one, cutoff: nil}, 101) == true)
    law(delayed(), expects: DataGate.held?(%{id: nil, cutoff: 100}, 100) == true)
    law(resumed(), expects: DataGate.held?(%{id: nil, cutoff: 100}, 101) == false)
  end
end
