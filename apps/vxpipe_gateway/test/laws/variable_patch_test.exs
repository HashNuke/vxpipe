defmodule Vxpipe.Gateway.HTTP.VariablePatchLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Gateway.HTTP.VariablePatches
  @moduletag :laws
  # The room owns queue acknowledgement, while the HTTP adapter reports its receipt.
  laws "a pending continuation is never reported as accepted" do
    law(pending(), expects: VariablePatches.status(:pending) == 202)
    law(silent(), expects: VariablePatches.status(:not_requested) == 200)
    law(acknowledged(), expects: VariablePatches.status(:accepted) == 200)
  end
end
