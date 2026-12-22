defmodule Vxpipe.CallEngine.NativeInputTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws
  alias Vxpipe.CallEngine.RoomAuthority.NativeInput

  laws "external transcription must be visible to the active desk" do
    law(visible(), expects: NativeInput.eligible?("a", "a", true, true))
    law(denied(), expects: not NativeInput.eligible?("a", "a", true, false))
    law(replaced(), expects: not NativeInput.eligible?("b", "a", true, true))
    law(blank(), expects: not NativeInput.eligible?("a", "a", false, true))
  end

  laws "only uninterrupted preamble completion may release a current proposal" do
    law(done(), expects: NativeInput.release?(true, false, 0, "a", "a"))
    law(cut(), expects: not NativeInput.release?(false, false, 0, "a", "a"))
    law(overlap(), expects: not NativeInput.release?(true, true, 0, "a", "a"))
    law(other(), expects: not NativeInput.release?(true, false, 1, "a", "a"))
    law(superseded(), expects: not NativeInput.release?(true, false, 0, "a", "b"))
  end

  # The room supplies the final's route permission and completed command identity.
  laws "only the latest completed caller turn can release its proposal" do
    law(current(), expects: NativeInput.ready?(true, 0, "a", "a"))
    law(hidden(), expects: not NativeInput.ready?(false, 0, "a", "a"))
    law(interrupted(), expects: not NativeInput.ready?(true, 1, "a", "a"))
    law(stale(), expects: not NativeInput.ready?(true, 0, "a", "b"))
  end
end
