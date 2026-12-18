defmodule Vxpipe.Gateway.Telephony.SIP.DiagnosticInvitationLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Vxpipe.Gateway.Telephony.SIP.Incoming
  @moduletag :laws

  # Server policy validates the configured numeric endpoint. Sipper pins
  # TLS and the PBX rewrites the identity from its authenticated endpoint.
  laws "a diagnostic marker requires the reserved caller" do
    law(no_default(), expects: not Incoming.reserved_caller?(nil, nil))
    law(no_other_caller(), expects: not Incoming.reserved_caller?("1001", "1002"))
    law(trusted_origin(), expects: Incoming.reserved_caller?("1001", "1001"))
  end
end
