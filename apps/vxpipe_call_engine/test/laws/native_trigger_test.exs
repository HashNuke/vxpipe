defmodule Vxpipe.CallEngine.NativeTriggerTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws
  alias Vxpipe.CallEngine.RoomAuthority.NativeTrigger

  # Attachment, activation and transcript access are enforced separately by the room.
  laws "only a completed current turn can supply native transfer evidence" do
    law(valid(), expects: NativeTrigger.matches?("a", "a", "a", 0))
    law(earlier(), expects: not NativeTrigger.matches?("b", "a", "a", 0))
    law(other(), expects: not NativeTrigger.matches?("a", "b", "a", 0))
    law(old(), expects: not NativeTrigger.matches?("a", "a", "b", 0))
    law(pending(), expects: not NativeTrigger.matches?("a", "a", "a", 1))
    law(recognizing(), expects: not NativeTrigger.matches?({:recognizing, "a"}, "a", "a", 0))
  end
end
