defmodule Vxpipe.CallEngine.DataRequest.LifecycleLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.DataRequest.Lifecycle
  @moduletag :laws
  # The room supplies the result of monotonic deadline and remaining budget comparisons.
  laws "only the live unspent attempt settles" do
    law(spent(matches, timely), expects: Lifecycle.settleable?(false, matches, timely) == false)
    law(wrong(), expects: Lifecycle.settleable?(true, false, true) == false)
    law(late(), expects: Lifecycle.settleable?(true, true, false) == false)
    law(current(), expects: Lifecycle.settleable?(true, true, true) == true)
  end

  laws "per-participant duplicate admission" do
    law(success(window, budget), expects: Lifecycle.decision(true, window, budget) == :succeeded)
    law(pending(), expects: Lifecycle.decision(nil, true, true) == :pending)
    law(rejected(), expects: Lifecycle.decision(false, true, true) == :pending)
    law(exhausted(), expects: Lifecycle.decision(nil, false, false) == :exhausted)
    law(eligible(), expects: Lifecycle.decision(false, false, true) == :requested)
  end
end
