defmodule Vxpipe.Gateway.Telephony.SIP.AsteriskLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Vxpipe.Gateway.Telephony.OutgoingLegDialer
  alias Vxpipe.Gateway.Telephony.SIP.Asterisk.Server
  alias Vxpipe.Gateway.Telephony.SIP.Registration

  @moduletag :laws

  # Inputs have been parsed as IPv4 addresses. Exact server, port, account,
  # tenant and revision matching are exercised at the Gateway boundary.
  laws "rejected logins stay parked until revision replacement" do
    law(no_rejected_retry(), expects: not Registration.retry?(:rejected))
    law(network_retry(), expects: Registration.retry?(:unreachable))
  end

  laws "approved private IPv4 addresses" do
    law(private_first(), expects: Server.private?({172, 16, 0, 1}))
    law(private_last(), expects: Server.private?({172, 31, 255, 254}))
    law(private_off_by_one(), expects: not Server.private?({172, 32, 0, 1}))
    law(no_metadata(), expects: not Server.private?({169, 254, 169, 254}))
    law(no_loopback(), expects: not Server.private?({127, 0, 0, 1}))
    law(no_public(), expects: not Server.private?({203, 0, 113, 12}))
  end

  laws "private transfers have no carrier fallback" do
    law(no_telnyx(), expects: not OutgoingLegDialer.supported?(:telnyx, :transfer, true))
    law(no_twilio(), expects: not OutgoingLegDialer.supported?(:twilio, :transfer, true))
    law(no_initial(), expects: not OutgoingLegDialer.supported?(:asterisk, :initial, true))

    law(no_carrier_reference(),
      expects: not OutgoingLegDialer.supported?(:asterisk, :transfer, false)
    )

    law(private_transfer(), expects: OutgoingLegDialer.supported?(:asterisk, :transfer, true))
  end

  # Peer list comes from the approved, fixed TLS route. Tests check the SIP
  # URI, the certificate reference and the origin challenge scope together.
  laws "a private INVITE targets exactly one approved PBX" do
    law(fixed_peer(),
      expects: Registration.invite_origin(:asterisk, [:approved], :name) == {:peer, :approved}
    )

    law(missing_peer(),
      expects: Registration.invite_origin(:asterisk, [], :name) == :error
    )

    law(multiple_peers(),
      expects: Registration.invite_origin(:asterisk, [:one, :two], :name) == :error
    )

    law(carrier_domain(),
      expects: Registration.invite_origin(:telnyx, [:peer], :name) == {:domain, :name}
    )
  end
end
