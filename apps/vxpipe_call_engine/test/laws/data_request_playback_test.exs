defmodule Vxpipe.CallEngine.DataRequest.PlaybackLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.RoomAuthority.{DataPlayback, NativeCue}
  alias Vxpipe.CallEngine.Capability.SpeechToSpeech.DataOutput
  @moduletag :laws

  # Bursts can end before the provider has produced its full announcement.
  # A non-idle provider must establish a new quiet interval after each burst.
  laws "a queued burst prevents confirmation even after a quiet interval" do
    law(busy(), expects: DataOutput.assessment(:busy, true) == :recheck)
    law(unknown(), expects: DataOutput.assessment(:unavailable, false) == :recheck)
    law(first_gap(), expects: DataOutput.assessment({:quiet, 800}, false) == {:quiet, 800})
    law(second_gap(), expects: DataOutput.assessment({:quiet, 800}, true) == :confirm)
    law(idle(), expects: DataOutput.assessment(:idle, false) == :confirm)
  end

  # The owner matches capability, activation, result and output sequence
  # before this final test. An interruption contributes zero played time.
  laws "only confirmed native audio starts the loop" do
    law(interrupted(), expects: NativeCue.spoken?(0) == false)
    law(invalid(), expects: NativeCue.spoken?(-1) == false)
    law(played(), expects: NativeCue.spoken?(1) == true)
  end

  # Each key identifies the exact connection, correlation and command.
  # The initiating turn might already have left the room's active set.
  laws "coordinator loss retires the source even before the continuation starts" do
    law(early(), expects: DataPlayback.lost_turns(:source, nil) == [:source])
    law(announcing(), expects: DataPlayback.lost_turns(:source, :cue) == [:source, :cue])
  end

  # The room serializes turn settlement with transfer and response.
  laws "only a current unexpired wait can begin playing after a spoken cue" do
    law(waiting(), expects: DataPlayback.eligible?(true, true, true) == true)
    law(settled(), expects: DataPlayback.eligible?(false, true, true) == false)
    law(expired(), expects: DataPlayback.eligible?(true, false, true) == false)
    law(transfer(), expects: DataPlayback.eligible?(true, true, false) == false)
  end
end
