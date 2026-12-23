defmodule Vxpipe.Calls.ProbePolicyLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Vxpipe.Calls.ProbePolicy
  @moduletag :laws

  # The storage codec preserves this marker. The database test checks redemption
  # and Gateway tests cover loss of the authority and the single granted leg.
  laws "a stored diagnostic cannot mint a replacement admission" do
    law(no_new_join(),
      expects:
        ProbePolicy.allow_new_token(%{plan: %{diagnostic: true}}) == {:error, :probe_denied}
    )

    law(ordinary_call(),
      expects: ProbePolicy.allow_new_token(%{plan: %{diagnostic: false}}) == :ok
    )

    law(legacy_call(), expects: ProbePolicy.allow_new_token(%{plan: %{}}) == :ok)
  end

  laws "a private Entry probe pins both phones in order" do
    law(ordered(), expects: ProbePolicy.approved_route?([1, 2], [1, 2], [1, 2]))
    law(swapped(), expects: not ProbePolicy.approved_route?([1, 2], [2, 1], [1, 2]))
    law(unapproved(), expects: not ProbePolicy.approved_route?([2, 1], [2, 1], [1, 2]))
    law(extra(), expects: not ProbePolicy.approved_route?([1, 2], [1, 2, 3], [1, 2]))
  end
end
