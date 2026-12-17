defmodule Vxpipe.CallEngine.AsteriskAccountLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.Telephony.AsteriskAccount
  @moduletag :laws

  # The flow parser validates the selected ID's UUID syntax before binding.
  laws "a PBX destination requires an explicit matching SIP login" do
    law(valid(), expects: AsteriskAccount.bound?("sip", "a", "a"))
    law(wrong_account(), expects: not AsteriskAccount.bound?("sip", "a", "b"))
    law(missing_type(), expects: not AsteriskAccount.bound?(nil, "a", "a"))
  end
end
