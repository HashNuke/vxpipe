defmodule Vxpipe.Persistence.VariableGrantsLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Persistence.VariableGrants
  @moduletag :laws
  # The adapter compares the submitted object to %{} and validates all field names.
  # Database tests cover the joins on tenant, active key and flow.
  laws "grant replacement" do
    law(empty(valid), expects: VariableGrants.change(true, valid) == :revoke)
    law(invalid(), expects: VariableGrants.change(false, false) == :invalid)
    law(scoped(), expects: VariableGrants.change(false, true) == :replace)
  end
end
