defmodule Vxpipe.CallEngine.StaffDepartureTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws

  # Inputs describe a terminal hangup from the current accepted phone leg.
  alias Vxpipe.CallEngine.RoomAuthority.EndCall

  laws "last staff hangup respects pending handoffs and other participants" do
    law(last(), expects: EndCall.last_staff?(false, 0))
    law(another(), expects: not EndCall.last_staff?(false, 1))
    law(handoff(), expects: not EndCall.last_staff?(true, 0))
  end
end
