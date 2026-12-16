defmodule Vxpipe.CallEngine.DataRequest.DeliveryLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.RoomAuthority.VariableEvents
  @moduletag :laws

  # Inputs abstract the original activation, live caller attachment and
  # outstanding turns, including playback and pending handoff.
  laws "only the active requester and caller can resume at a safe boundary" do
    law(departed(), expects: VariableEvents.route(false, true, true) == :withdraw)
    law(detached(), expects: VariableEvents.route(true, false, true) == :withdraw)
    law(busy(), expects: VariableEvents.route(true, true, false) == :wait)
    law(replaced(), expects: VariableEvents.route(false, true, false) == :withdraw)
    law(idle(), expects: VariableEvents.route(true, true, true) == :ready)
  end
end
