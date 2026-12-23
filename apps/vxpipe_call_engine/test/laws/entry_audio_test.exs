defmodule Vxpipe.CallEngine.EntryAudioTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws
  alias Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.HumanMediaHandoff

  laws "only the caller hears waiting audio during automatic phone entry" do
    law(ring(), expects: HumanMediaHandoff.play_for?(true, true, :wait))
    law(no_join(), expects: not HumanMediaHandoff.play_for?(true, false, :wait))
    law(no_caller_cue(), expects: not HumanMediaHandoff.play_for?(true, true, :cue))
    law(no_staff_cue(), expects: not HumanMediaHandoff.play_for?(true, false, :cue))
    law(ordinary(), expects: HumanMediaHandoff.play_for?(false, false, :cue))
  end
end
