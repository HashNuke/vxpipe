defmodule Vxpipe.Gateway.SIPAccountAPILawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Vxpipe.Gateway.HTTP.SIPAccounts

  @moduletag :laws
  # The authentication adapter establishes tenant identity and scope membership.
  laws "tenant API credential administration" do
    law(other_tenant(), expects: not SIPAccounts.tenant_allowed?(false, true))
    law(calls_only(), expects: not SIPAccounts.tenant_allowed?(true, false))
    law(full_access(), expects: SIPAccounts.tenant_allowed?(true, true))
  end
end
