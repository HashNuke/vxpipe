defmodule Vxpipe.Calls.VariableActivityLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Calls.VariableActivity
  @moduletag :laws

  # The presenter compares both changed paths and the touched sections
  # because a decision field may be unchanged in a successful response.
  laws "a hidden decision must not be inferred from its verdict" do
    law(partial_accept(), expects: VariableActivity.outcome(false, true) == nil)
    law(partial_reject(), expects: VariableActivity.outcome(false, false) == nil)
    law(visible_reject(), expects: VariableActivity.outcome(true, false) == false)
    law(visible_accept(), expects: VariableActivity.outcome(true, true) == true)
    law(no_decision(), expects: VariableActivity.outcome(true, nil) == nil)
  end
end
