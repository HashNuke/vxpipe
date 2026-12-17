defmodule Vxpipe.Gateway.Telephony.SIP.RegistrationKeepaliveLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Gateway.Telephony.SIP.Registration

  @moduletag :laws

  laws "only the private PBX uses registration refresh without a required pong" do
    law(private_pbx(), expects: not Registration.require_pong?(:asterisk))
    law(carrier(), expects: Registration.require_pong?(:telnyx))
  end
end
