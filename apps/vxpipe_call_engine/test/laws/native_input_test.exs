defmodule Vxpipe.CallEngine.NativeInputTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws
  alias Vxpipe.CallEngine.RoomAuthority.NativeInput

  # The room supplies the final's route permission and completed command identity.
  laws "only the latest completed caller turn can release its proposal" do
    law(current(), expects: NativeInput.ready?(true, 0, "a", "a"))
    law(hidden(), expects: not NativeInput.ready?(false, 0, "a", "a"))
    law(interrupted(), expects: not NativeInput.ready?(true, 1, "a", "a"))
    law(stale(), expects: not NativeInput.ready?(true, 0, "a", "b"))
  end
end
