defmodule Vxpipe.Gateway.Telephony.SIP.SecureMediaTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Gateway.Telephony.SIP.{SDP, SecureMedia}

  @ip {192, 0, 2, 1}
  @ports 16_384..32_768
  @rtp <<128, 0, 1::16, 160::32, 8080::32, 0::1280>>
  @report <<128, 201, 1::16, 8080::32>>

  test "keys stay per leg and RTP and RTCP reject clear, forged and replayed packets" do
    a = SecureMedia.key()
    b = SecureMedia.key()
    refute a == b
    assert {:ok, first} = SecureMedia.open(a, b)
    assert {:ok, second} = SecureMedia.open(b, a)
    assert {:error, _} = SecureMedia.open(a, a)

    for {type, packet} <- [rtp: @rtp, rtcp: @report] do
      assert {:ok, wire} = SecureMedia.protect(first, type, packet)
      refute wire == packet
      assert {:error, _} = SecureMedia.unprotect(second, type, packet)

      altered =
        binary_part(wire, 0, byte_size(wire) - 1) <> <<Bitwise.bxor(:binary.last(wire), 1)>>

      assert {:error, _} = SecureMedia.unprotect(second, type, altered)
      assert {:ok, ^packet} = SecureMedia.unprotect(second, type, wire)
      assert {:error, _} = SecureMedia.unprotect(second, type, wire)
    end
  end

  test "an offer may list several crypto suites but an answer must pick one" do
    key = SecureMedia.key()
    base = SDP.description(@ip, 18000, 101, key, 5)
    extra = "a=crypto:2 AES_CM_128_HMAC_SHA1_32 inline:#{Base.encode64(SecureMedia.key())}\r\n"
    offer = String.replace(base, "a=crypto:", extra <> "a=crypto:")
    assert {:ok, %{key: ^key, tag: 5}} = SDP.negotiate(offer, [@ip], @ports, :srtp)
    assert {:error, _} = SDP.negotiate(offer, [@ip], @ports, :srtp, :answer)

    assert {:error, _} =
             SDP.negotiate(String.replace(offer, "crypto:2", "crypto:5"), [@ip], @ports, :srtp)

    assert {:error, _} =
             SDP.negotiate(String.replace(offer, "SHA1_80", "SHA1_32"), [@ip], @ports, :srtp)
  end

  test "secure SDP requires a valid media-level SRTP key and prohibits downgrade" do
    local = SecureMedia.key()
    offer = SDP.description(@ip, 18000, 101, local)
    assert offer =~ "RTP/SAVP 0 101"
    assert offer =~ "a=crypto:1 AES_CM_128_HMAC_SHA1_80 inline:"
    assert {:ok, %{key: ^local, dtmf: 101}} = SDP.negotiate(offer, [@ip], @ports, :srtp)
    assert {:error, _} = SDP.negotiate(offer, [@ip], @ports)

    for invalid <- [
          SDP.description(@ip, 18000, 101),
          String.replace(offer, "SAVP", "AVP"),
          String.replace(offer, "inline:", "inline:bad"),
          String.replace(offer, "inline:", "unknown:"),
          String.replace(offer, "SHA1_80", "SHA1_32"),
          String.replace(offer, ~r/a=crypto:[^\r]+/, "\\0 UNENCRYPTED_SRTP"),
          String.replace(offer, ~r/a=crypto:[^\r]+/, "\\0\r\n\\0")
        ] do
      assert {:error, :incompatible_sdp} = SDP.negotiate(invalid, [@ip], @ports, :srtp)
    end
  end
end
