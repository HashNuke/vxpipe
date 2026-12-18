defmodule Vxpipe.Gateway.Telephony.SIP.SDPTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Gateway.Telephony.SIP.SDP

  @ip {192, 0, 2, 1}
  @offer "v=0\r\no=- 1 1 IN IP4 192.0.2.1\r\ns=-\r\nc=IN IP4 192.0.2.1\r\nt=0 0\r\nm=audio 18000 RTP/AVP 8 0 110\r\na=rtpmap:110 telephone-event/8000\r\na=fmtp:110 0-15\r\na=ptime:20\r\n"

  test "selects G722 per dialog and validates answers against offered static payloads" do
    offer = String.replace(@offer, "8 0 110", "0 9 110")

    assert {:ok, %{codec: :g722}} =
             SDP.negotiate(offer, [@ip], 18000..18001, :loopback, :offer, [:g722, :pcmu])

    assert {:ok, %{codec: :pcmu}} = SDP.negotiate(offer, [@ip], 18000..18001)
    assert SDP.description(@ip, 18000, 101, nil, 1, [:g722, :pcmu]) =~ "RTP/AVP 9 0 101"
    answer = SDP.description(@ip, 18000, nil, nil, 1, [:g722])
    assert answer =~ "a=rtpmap:9 G722/8000"

    assert {:ok, %{codec: :g722}} =
             SDP.negotiate(answer, [@ip], 18000..18001, :loopback, :answer, [:g722, :pcmu])

    assert {:error, _} = SDP.negotiate(answer, [@ip], 18000..18001, :loopback, :answer, [:pcmu])

    for invalid <- [
          offer,
          String.replace(answer, "G722/8000", "G722/16000"),
          answer <> "a=rtpmap:9 PCMU/8000\r\n"
        ] do
      assert {:error, _} =
               SDP.negotiate(invalid, [@ip], 18000..18001, :loopback, :answer, [:g722, :pcmu])
    end
  end

  test "Diago can retain both offered codecs, and an event range excluding 1 cannot accept" do
    for order <- ["9 0", "0 9"] do
      body = String.replace(@offer, "8 0 110", order <> " 101") |> String.replace("110", "101")

      assert {:ok, %{codec: :g722, receive_pts: [9, 0]}} =
               SDP.negotiate(body, [@ip], 18000..18001, :loopback, :answer, [:g722, :pcmu])
    end

    assert {:ok, %{dtmf: nil}} =
             SDP.negotiate(String.replace(@offer, "0-15", "2-9"), [@ip], 18000..18001)
  end

  test "a restricted telephone-event offer cannot widen its negotiated digit set" do
    body = String.replace(@offer, "0-15", "1,3-5,16")
    assert {:ok, peer} = SDP.negotiate(body, [@ip], 18000..18001)
    assert peer.dtmf == 110
    assert peer.digits == [1, 3, 4, 5]

    assert SDP.description(@ip, 18000, peer.dtmf, nil, 1, [:pcmu], peer.digits) =~
             "a=fmtp:110 1,3,4,5"

    assert {:error, _} = SDP.negotiate(body <> "a=fmtp:110 0-15\r\n", [@ip], 18000..18001)
  end

  test "only media in the configured IPv4 network is negotiable" do
    alias Vxpipe.Gateway.Telephony.SIP.MediaNetwork

    acl = [MediaNetwork.parse!("192.0.2.0/25")]
    assert {:ok, _} = SDP.negotiate(@offer, acl, 16_384..32_768)
    outside = String.replace(@offer, "192.0.2.1", "192.0.2.128")
    assert {:error, :incompatible_sdp} = SDP.negotiate(outside, acl, 16_384..32_768)

    for invalid <- ["192.0.2.1/25", "0.0.0.0/0", "224.0.0.0/24", "192.0.2.1/33"] do
      assert_raise ArgumentError, fn -> MediaNetwork.parse!(invalid) end
    end
  end

  test "answer selects PCMU and echoes the offered telephone-event payload number" do
    assert {:ok, peer} = SDP.negotiate(@offer, [@ip], 16_384..32_768)
    assert peer == %{codec: :pcmu, ip: @ip, port: 18000, dtmf: 110}
    answer = SDP.description({192, 0, 2, 2}, 20000, peer.dtmf)
    assert answer =~ "m=audio 20000 RTP/AVP 0 110\r\n"
    assert answer =~ "a=rtpmap:110 telephone-event/8000\r\n"

    assert {:ok, %{ip: {192, 0, 2, 2}, port: 20000}} =
             SDP.negotiate(answer, [{192, 0, 2, 2}], 20000..20002)
  end

  test "an explicit RTCP attribute must agree with the negotiated adjacent port and address" do
    for value <- ["18001", "18001 IN IP4 192.0.2.1"] do
      body = @offer <> "a=rtcp:#{value}\r\n"
      assert {:ok, _} = SDP.negotiate(body, [@ip], 16_384..32_768)
      assert {:error, _} = SDP.negotiate(body, [@ip], 18000..18000)
      assert {:error, _} = SDP.negotiate(body <> "a=rtcp:18001\r\n", [@ip], 16_384..32_768)
    end

    for value <- ["18002", "18001 IN IP4 192.0.2.2", "18001 IN IP6 ::1"] do
      assert {:error, _} = SDP.negotiate(@offer <> "a=rtcp:#{value}\r\n", [@ip], 16_384..32_768)
    end
  end

  test "untrusted endpoints and incompatible audio cannot arm a room" do
    for offer <- [
          "malformed",
          String.replace(@offer, "192.0.2.1", "192.0.2.3"),
          String.replace(@offer, "18000", "5060"),
          String.replace(@offer, "8 0 110", "8 110"),
          String.replace(@offer, "RTP/AVP", "RTP/SAVP"),
          String.replace(@offer, "ptime:20", "ptime:40"),
          @offer <> "a=rtcp:20001 IN IP4 192.0.2.3\r\n",
          @offer <> "a=rtcp-mux\r\n",
          @offer <> "a=inactive\r\n",
          @offer <> "a=rtpmap:0 PCMA/8000\r\n",
          @offer <> "m=audio 18002 RTP/AVP 0\r\n"
        ] do
      assert {:error, :incompatible_sdp} = SDP.negotiate(offer, [@ip], 16_384..32_768)
    end
  end
end
