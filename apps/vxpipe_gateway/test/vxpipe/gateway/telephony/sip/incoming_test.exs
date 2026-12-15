defmodule Vxpipe.Gateway.Telephony.SIP.IncomingTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Gateway.Telephony.SIP.{Incoming, SDP, SecureMedia}

  test "only a verified registrar may deliver a configured DID using a login contact" do
    ip = {127, 0, 0, 1}

    config = %{
      media: :srtp,
      transport: :tls,
      domain: "sip.telnyx.eu",
      username: "assignedLogin",
      numbers: ["+15550001000"],
      remote_media_ips: [ip],
      remote_media_ports: 20000..20009
    }

    admission = %{
      transport: :tls,
      verified_identity: config.domain,
      target: "sip:assignedLogin@localhost;transport=tls",
      reported_to: "<sip:+15550001000@sip.telnyx.eu>",
      reported_from: "<sip:+15550001001@localhost>",
      deadline: 100,
      offer: {"application/sdp", SDP.description(ip, 20000, 101, SecureMedia.key())}
    }

    assert {:ok, %{to: "+15550001000"}} = Incoming.new(config, :test, admission)

    for change <- [
          %{transport: :udp},
          %{verified_identity: "other"},
          %{target: "sip:other@localhost"},
          %{reported_to: "<sip:+15550001111@sip.telnyx.eu>"}
        ] do
      assert {:error, :unsupported_invitation} =
               Incoming.new(config, :test, Map.merge(admission, change))
    end
  end

  test "an encrypted trunk declines a clear offer before admission" do
    ip = {127, 0, 0, 1}

    config = %{
      media: :srtp,
      numbers: ["+15550001000"],
      remote_media_ips: [ip],
      remote_media_ports: 20000..20009
    }

    offer = SDP.description(ip, 20000, 101)

    admission = %{
      target: "sip:+15550001000@localhost",
      reported_from: "<sip:+15550001001@localhost>",
      deadline: 100,
      offer: {"application/sdp", offer}
    }

    assert {:error, :unsupported_invitation} = Incoming.new(config, :test, admission)
    secure = SDP.description(ip, 20000, 101, SecureMedia.key(), 5)

    assert {:ok, %{peer: %{tag: 5}}} =
             Incoming.new(config, :test, %{admission | offer: {"application/sdp", secure}})
  end
end
