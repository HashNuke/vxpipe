defmodule Vxpipe.Gateway.HTTP.VariablePatchLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Gateway.HTTP.VariablePatches
  @moduletag :laws
  # The path ID is authoritative. Duplicate headers are rejected before this decision.
  laws "a response cannot substitute another retry key" do
    law(conflict(),
      expects: VariablePatches.response_key(false, false) == {:error, :invalid_patch}
    )

    law(missing(same), expects: VariablePatches.response_key(true, same) == :ok)
    law(same(), expects: VariablePatches.response_key(false, true) == :ok)
  end

  # The room owns queue acknowledgement, while the HTTP adapter reports its receipt.
  laws "a pending continuation is never reported as accepted" do
    law(withdrawn(), expects: VariablePatches.status(nil, :timestamp) == 200)
    law(pending(), expects: VariablePatches.status(nil, nil) == 202)
    law(acknowledged(), expects: VariablePatches.status(:timestamp, nil) == 200)
  end
end
