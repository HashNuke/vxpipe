defmodule Vxpipe.CallEngine.DataRequest.AccessLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.DataRequest.Access
  @moduletag :laws

  # Normal route permission is checked first. Selection includes legacy transfer-wide rules.
  laws "only the source agent can require success for its outgoing transfer" do
    law(direct(), expects: not Access.protects_route?(:c, :a, true))
    law(selected(), expects: Access.protects_route?(:c, :c, true))
    law(other_destination(), expects: not Access.protects_route?(:c, :c, false))
  end

  # Both snapshots include the granted requests and the exact destination pins.
  laws "a destination check cannot revive an earlier decision" do
    law(lost(), expects: not Access.unchanged?(:grant, :forbidden))
    law(changed(), expects: not Access.unchanged?(:first, :second))
    law(retained(), expects: Access.unchanged?(:grant, :grant))
  end

  # Subject keys are grouped across all returned sections. Model arguments
  # must match a single non-null value, preserving its original type.
  laws "protected tool argument identity" do
    law(exact(), expects: Access.argument?([3], 3))
    law(coerced(), expects: not Access.argument?([3], 3.0))
    law(null_value(), expects: not Access.argument?([nil], nil))
    law(ambiguous(), expects: not Access.argument?([3, 3], 3))
    law(absent(), expects: not Access.argument?(nil, 3))
  end

  # Inputs come from the room ledger and exact response comparison.
  laws "protected dispatch" do
    law(undecided(), expects: Access.grant?(nil, true) == false)
    law(denied(), expects: Access.grant?(false, true) == false)
    law(substitution(), expects: Access.grant?(true, false) == false)
    law(approved(), expects: Access.grant?(true, true) == true)
  end
end
