defmodule Vxpipe.CallEngine.EntryAudioTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws
  alias Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.TransferSound

  laws "only the caller hears waiting audio during automatic phone entry" do
    law(ring(), expects: TransferSound.play_for?(true, true, :wait))
    law(no_join(), expects: not TransferSound.play_for?(true, false, :wait))
    law(no_caller_cue(), expects: not TransferSound.play_for?(true, true, :cue))
    law(no_staff_cue(), expects: not TransferSound.play_for?(true, false, :cue))
    law(ordinary(), expects: TransferSound.play_for?(false, false, :cue))
  end
end
