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
end
