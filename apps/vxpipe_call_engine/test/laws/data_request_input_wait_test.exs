defmodule Vxpipe.CallEngine.DataRequest.InputWaitLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.Capability.SpeechToSpeech.DataEvents
  alias Vxpipe.CallEngine.Media.DataGate
  alias Vxpipe.CallEngine.Media.Ingress.{EndpointSilence, WaitGap}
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

  # An existing turn needs a gap even while new speech is held.
  laws "a recognizer gets only silence while held and no late gap after release" do
    law(muted(), expects: DataGate.recognizer(%{id: :one, cutoff: nil}, 101, true) == :silence)
    law(busy(), expects: DataGate.recognizer(%{id: :one, cutoff: nil}, 101, false) == :drop)
    law(stale(), expects: DataGate.recognizer(%{id: nil, cutoff: 100}, 100, true) == :drop)
    law(fresh(), expects: DataGate.recognizer(%{id: nil, cutoff: 100}, 101, false) == :pass)
  end

  # Use 5 ms units. A tick cannot inject more than 100 ms. Count
  # previously muted caller audio against the same deadline.
  laws "a paused microphone gets only missing recognizer time" do
    law(paused(), expects: EndpointSilence.missing(100_000, 0) == 100)
    law(sparse(), expects: EndpointSilence.missing(100_000, 20_000) == 80)
    law(partial(), expects: EndpointSilence.missing(100_000, 99_000) == 0)
    law(early(), expects: EndpointSilence.missing(100_000, 110_000) == 0)
    law(bounded(), expects: EndpointSilence.missing(600_000, 50_000) == 100)
  end

  # Depth counts the in-flight delivery until its acknowledgement.
  laws "a timing packet inside an endpoint snapshot cannot be extended" do
    law(snapshot(), expects: WaitGap.sealed?(2, 2))
    law(later(), expects: not WaitGap.sealed?(2, 3))
    law(draining(), expects: WaitGap.sealed?(1, 1))
  end

  # A coalesced timing gap can supply multiple 120 ms Opus packets.
  # The effective byte limit is bounded by the track and per-frame ceiling.
  laws "a recognizer gap cannot consume unbounded space" do
    law(last_packet(), expects: WaitGap.fits?(7, 120, 120))
    law(too_many(), expects: not WaitGap.fits?(8, 120, 120))
    law(too_large(), expects: not WaitGap.fits?(0, 121, 120))
  end
end
