defmodule Vxpipe.Calls.DataRequestPolicyLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Calls.DataRequestPolicy
  @moduletag :laws

  # The flow parser supplies a boolean. Destination checks have separate integration tests.
  laws "operator approval precedes export" do
    law(no_consent(), expects: not DataRequestPolicy.approved?(false))
    law(no_implicit_consent(), expects: not DataRequestPolicy.approved?(nil))
    law(approved(), expects: DataRequestPolicy.approved?(true))
  end
end
