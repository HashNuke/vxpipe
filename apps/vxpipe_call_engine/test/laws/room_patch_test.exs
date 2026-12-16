defmodule Vxpipe.CallEngine.RoomPatchLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.RoomAuthority.VariableUpdates
  @moduletag :laws
  # The room compares the authenticated incarnation to its immutable identity.
  laws "external commands cannot migrate between incarnations" do
    law(stale(ready), expects: VariableUpdates.admission(false, ready) == {:error, :expired})
    law(preparing(), expects: VariableUpdates.admission(true, false) == {:error, :unavailable})
    law(current(), expects: VariableUpdates.admission(true, true) == :ok)
  end
end
