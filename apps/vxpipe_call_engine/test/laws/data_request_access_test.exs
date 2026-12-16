defmodule Vxpipe.CallEngine.DataRequest.AccessLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.DataRequest.Access
  @moduletag :laws

  # Inputs come from the room ledger and exact response comparison.
  laws "protected dispatch" do
    law(undecided(), expects: Access.grant?(nil, true) == false)
    law(denied(), expects: Access.grant?(false, true) == false)
    law(substitution(), expects: Access.grant?(true, false) == false)
    law(approved(), expects: Access.grant?(true, true) == true)
  end
end
