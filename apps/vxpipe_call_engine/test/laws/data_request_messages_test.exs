defmodule Vxpipe.CallEngine.DataRequest.MessageLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.RoomAuthority.CallerMessages
  @moduletag :laws

  # Finality, caller identity and permissions come from the room and
  # transcript router. Session admission supplies the LLM equivalent.
  laws "only visible complete bounded caller messages can enter a request" do
    law(hidden(), expects: not CallerMessages.visible?(false, true))
    law(empty(), expects: not CallerMessages.visible?(true, false))
    law(visible(), expects: CallerMessages.visible?(true, true))
    law(limit(), expects: CallerMessages.fits?(65_536, 128))
    law(overflow(), expects: not CallerMessages.fits?(65_537, 1))
    law(full(), expects: not CallerMessages.fits?(129, 129))
  end
end
