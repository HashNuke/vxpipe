defmodule Vxpipe.CallEngine.RecordedRoomAssetsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws
  alias Vxpipe.CallEngine.Recording.EgressHandoff

  # Call plans pin caller identity independently of transport connection IDs.
  laws "only the caller supplies the room track in a planned call" do
    law(staff(), expects: not EgressHandoff.room_audio?("caller", "staff"))
    law(caller(), expects: EgressHandoff.room_audio?("caller", "caller"))
    law(unbound(), expects: not EgressHandoff.room_audio?("caller", nil))
  end
end
