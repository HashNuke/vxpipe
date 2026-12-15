defmodule Vxpipe.Gateway.Telephony.SIP.RTPTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Gateway.Telephony.SIP.RTP
  alias ExRTP.Packet

  @peer %{ip: {127, 0, 0, 1}, port: 18000, dtmf: 110}
  @source {{127, 0, 0, 1}, 18000}
  @audio :binary.copy(<<0x7F>>, 160)

  test "only the pinned peer and first SSRC deliver ordered PCMU through wraparound" do
    rtp = RTP.new(@peer)
    first = frame(65535, 4_294_967_136)
    assert {:drop, ^rtp} = RTP.receive_packet(rtp, {{127, 0, 0, 1}, 18002}, first)
    assert {:drop, ^rtp} = RTP.receive_packet(rtp, @source, <<1, 2>>)

    assert {:audio, %{timestamp: 0, payload: @audio}, one} =
             RTP.receive_packet(rtp, @source, first)

    assert {:drop, ^one} = RTP.receive_packet(one, @source, first)
    assert {:drop, ^one} = RTP.receive_packet(one, @source, frame(0, 0, 2))

    assert {:audio, %{timestamp: 20, sequence_number: 65536}, two} =
             RTP.receive_packet(one, @source, frame(0, 0))

    assert {:drop, ^two} = RTP.receive_packet(two, @source, first)
  end

  test "a repeated RFC 4733 end packet produces one keypad action" do
    state = RTP.new(@peer)
    assert {:digit, "#", state} = RTP.receive_packet(state, @source, digit(4))
    assert {:drop, _} = RTP.receive_packet(state, @source, digit(5))
  end

  test "each playout advances the original deadline by exactly one frame" do
    alias Vxpipe.Gateway.Telephony.SIP.Jitter
    assert Jitter.next_deadline(-100) == -80
  end

  test "room output has an independent SSRC and a 20 ms RTP clock" do
    {first, state} = RTP.encode(RTP.new(@peer), @audio)
    {second, _} = RTP.encode(state, @audio)
    assert {:ok, a} = Packet.decode(first)
    assert {:ok, b} = Packet.decode(second)
    assert a.payload == @audio and b.payload_type == 0
    assert b.ssrc == a.ssrc
    assert b.sequence_number == rem(a.sequence_number + 1, 65536)
    assert b.timestamp == rem(a.timestamp + 160, 4_294_967_296)
  end

  defp frame(sequence, ts, ssrc \\ 1) do
    Packet.new(@audio, sequence_number: sequence, timestamp: ts, ssrc: ssrc) |> Packet.encode()
  end

  defp digit(sequence) do
    Packet.new(<<11, 128, 0, 160>>,
      payload_type: 110,
      sequence_number: sequence,
      timestamp: 200,
      ssrc: 1
    )
    |> Packet.encode()
  end
end
