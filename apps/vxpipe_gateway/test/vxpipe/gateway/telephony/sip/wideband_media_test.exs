defmodule Vxpipe.Gateway.Telephony.SIP.WidebandMediaTest do
  use ExUnit.Case, async: true

  alias ExRTCP.CompoundPacket
  alias ExRTCP.Packet.{Goodbye, ReceiverReport, SenderReport}
  alias Vxpipe.Gateway.Telephony.SIP.{G722, Owner, RTCP, RTP, SecureMedia}

  @ip {127, 0, 0, 1}
  @peer %{ip: @ip, port: 18000, codec: :g722, dtmf: 110}

  test "encrypted reports retain the 8 kHz clock, extended sequence and encoded octet count" do
    a = SecureMedia.key()
    b = SecureMedia.key()
    {:ok, sender} = SecureMedia.open(a, b)
    {:ok, receiver} = SecureMedia.open(b, a)
    state = RTP.new(@peer)
    state = %{state | tx: %{state.tx | sequence: 65535, timestamp: 4_294_967_136}}

    {state, stats} =
      Enum.reduce([0, 22000], {state, RTCP.new()}, fn time, {stream, stats} ->
        # Simulate contiguous send slots independent of SRTP setup and scheduler delays.
        stream = %{stream | tx: %{stream.tx | at: nil}}
        {raw, next} = RTP.encode(stream, <<0::1280>>)
        {:ok, protected} = SecureMedia.protect(sender, :rtp, raw)
        {:ok, plain} = SecureMedia.unprotect(receiver, :rtp, protected)
        {:audio, %{codec: :g722}, rx} = RTP.receive_packet(next, {@ip, 18000}, plain)
        {rx, RTCP.observe(stats, rx, time)}
      end)

    assert state.elapsed == 160
    {raw, stats} = RTCP.report(stats, state, false)
    {:ok, protected} = SecureMedia.protect(sender, :rtcp, raw)
    {:ok, plain} = SecureMedia.unprotect(receiver, :rtcp, protected)

    assert {:ok,
            [
              %SenderReport{
                packet_count: 2,
                octet_count: 320,
                reports: [%{jitter: 1, total_lost: 0, last_sequence_number: 65536}]
              },
              _
            ]} = CompoundPacket.decode(plain)

    {raw, _} = RTCP.report(stats, state, true)
    assert {:ok, [%ReceiverReport{}, _, %Goodbye{}]} = CompoundPacket.decode(raw)
  end

  test "a failed final UDP send or a dead codec ends the leg without counting or draining the frame" do
    for failure <- [:send, :codec] do
      {:ok, remote} = socket()
      {:ok, port} = :inet.port(remote)
      {:ok, audio} = socket()
      {:ok, control} = socket()
      {:ok, codec} = G722.open()
      handle = %Sipper.Invitation{account: self(), endpoint: self(), ref: make_ref()}

      state = %{
        handle: handle,
        stream_id: "staff",
        media_request: nil,
        quality: nil,
        codec_port: codec,
        ending: false,
        briefing: nil,
        crypto: :loopback,
        rtp: RTP.new(%{@peer | port: port - 1}),
        ports: %{rtp: audio, rtcp: control},
        stats: RTCP.new(),
        config: %{remote_media_ports: port..port}
      }

      case failure do
        :send -> :ok = :gen_udp.close(audio)
        :codec -> true = Port.close(codec)
      end

      frame = {:sip_pcm, "staff", <<0::5120>>, make_ref()}

      assert {:noreply, %{ending: true, rtp: nil, briefing: nil} = ended} =
               Owner.handle_info(frame, state)

      assert {:ok, {@ip, _, report}} = :gen_udp.recv(remote, 0, 1000)
      assert {:ok, [%ReceiverReport{}, _, %Goodbye{}]} = CompoundPacket.decode(report)
      assert {:noreply, ^ended} = Owner.handle_info(frame, ended)
      mark = make_ref()

      assert {:noreply, ^ended} =
               Owner.handle_info(
                 {:vxpipe_playback_command, "staff", :briefing_drain, self(), mark},
                 ended
               )

      assert_receive {:vxpipe_playback_ack, ^mark, {:error, :stream_unavailable}}
      if Port.info(codec), do: Port.close(codec)
      :gen_udp.close(remote)
    end
  end

  defp socket, do: :gen_udp.open(0, [:binary, ip: @ip, active: false])
end
