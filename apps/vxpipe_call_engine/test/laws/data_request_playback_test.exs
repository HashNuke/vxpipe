defmodule Vxpipe.CallEngine.DataRequest.PlaybackLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.RoomAuthority.DataPlayback
  @moduletag :laws

  # The room serializes turn settlement with transfer and response.
  laws "only a current unexpired wait can begin playing after a spoken cue" do
    law(waiting(), expects: DataPlayback.eligible?(true, true, true) == true)
    law(settled(), expects: DataPlayback.eligible?(false, true, true) == false)
    law(expired(), expects: DataPlayback.eligible?(true, false, true) == false)
    law(transfer(), expects: DataPlayback.eligible?(true, true, false) == false)
  end
end
