defmodule Vxpipe.Calls.VariablePatchLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Calls.VariablePatches
  @moduletag :laws
  # The call repository supplies the state, hangup intent and verified incarnation.
  laws "only verified running calls allow external writes" do
    law(hangup(state, verified),
      expects: VariablePatches.status(state, true, verified) == {:error, :expired}
    )

    law(stale(),
      expects: VariablePatches.status(:running, false, false) == {:error, :unavailable}
    )

    law(live(), expects: VariablePatches.status(:running, false, true) == :ok)
    law(ended(), expects: VariablePatches.status(:ended, false, true) == {:error, :expired})
  end
end
