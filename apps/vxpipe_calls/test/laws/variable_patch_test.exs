defmodule Vxpipe.Calls.VariablePatchLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Calls.VariablePatches
  @moduletag :laws
  # The active call and registered target are independent snapshots.
  laws "a request cannot be rerouted to a different incarnation or room" do
    law(replaced(), expects: VariablePatches.original(true, false) == {:error, :expired})
    law(moved(), expects: VariablePatches.original(false, true) == {:error, :expired})
    law(other(), expects: VariablePatches.original(false, false) == {:error, :expired})
    law(original(), expects: VariablePatches.original(true, true) == :ok)
  end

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
