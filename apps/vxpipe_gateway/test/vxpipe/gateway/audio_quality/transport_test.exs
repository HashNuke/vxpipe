defmodule Vxpipe.Gateway.AudioQuality.TransportTest do
  use ExUnit.Case, async: true

  alias ExRTCP.Packet.{ReceiverReport, ReceptionReport}
  alias ExRTP.Packet
  alias ExWebRTC.RTPCodecParameters
  alias Vxpipe.CallEngine.ConnectionAttachment
  alias Vxpipe.Gateway.AudioQuality.Observer
  alias Vxpipe.Gateway.Telephony.SIP.{Owner, RTCP, RTP}
  alias Vxpipe.Gateway.WebRTC.Connection

  @identity %{
    tenant_id: "tenant",
    room_id: "room",
    incarnation_id: "incarnation",
    participant_id: "caller"
  }
  @ip {127, 0, 0, 1}

  test "measures authenticated SIP arrival before reorder rejection and maps peer RTCP blocks" do
    {:ok, socket} = :gen_udp.open(0, ip: @ip, active: false)
    {:ok, control} = :gen_udp.open(0, ip: @ip, active: false)
    rtp = RTP.new(%{ip: @ip, port: 18000, dtmf: 101})
    observer = observe({:sip, :pcmu}, rtp.tx.ssrc)

    state = %{
      ports: %{rtp: socket, rtcp: control},
      crypto: :loopback,
      config: %{remote_media_ports: 18000..18001},
      source_epoch: make_ref(),
      rtp: %{rtp | source: 11, sequence: 50},
      queue: %{},
      queue_limit: 8,
      entry: nil,
      stats: RTCP.new(),
      quality: observer
    }

    for seq <- [46, 49, 47, 49] do
      payload = :binary.copy(<<0xAB>>, 160)
      frame = Packet.new(payload, sequence_number: seq, timestamp: seq * 160, ssrc: 11)

      assert {:noreply, ^state} =
               Owner.handle_info({:udp, socket, @ip, 18000, Packet.encode(frame)}, state)
    end

    for {port, seq} <- [{18001, 30}, {18002, 40}, {18001, 45}] do
      raw = ExRTCP.CompoundPacket.encode([report(rtp.tx.ssrc, seq, 160)])
      assert {:noreply, ^state} = Owner.handle_info({:udp, control, @ip, port, raw}, state)
    end

    Observer.finish(observer)
    assert_receive {:sample, %{direction: :inbound, received: 3, missing: 1}}

    assert_receive {:sample,
                    %{
                      direction: :outbound,
                      observation: :remote,
                      expected: 15,
                      missing: 0,
                      jitter_ms: 20.0
                    }}
  end

  test "comfort noise and alternate PCMU durations occupy valid sequence positions" do
    observer = observe({:sip, :pcmu}, 123)
    rtp = RTP.new(%{ip: @ip, port: 18000, dtmf: 101})

    for {seq, pt, size} <- [{1, 0, 160}, {2, 13, 1}, {3, 0, 80}, {4, 0, 320}, {5, 0, 160}] do
      payload = :binary.copy(<<0xAB>>, size)

      frame =
        Packet.new(payload,
          payload_type: pt,
          sequence_number: seq,
          timestamp: seq * 160,
          ssrc: 11
        )

      RTP.observe(observer, rtp, Packet.encode(frame))
    end

    Observer.finish(observer)
    assert_receive {:sample, %{direction: :inbound, received: 5, missing: 0}}
  end

  test "WebRTC uses the negotiated Opus clock and the sender SSRC for incoming RTCP" do
    observer = observe({:webrtc, :opus}, 123)

    codec = %RTPCodecParameters{
      payload_type: 111,
      mime_type: "audio/opus",
      clock_rate: 48_000,
      channels: 2
    }

    state = %{
      source_receiver: self(),
      source_epoch: make_ref(),
      peer_connection: self(),
      audio_tracks: %{"track" => %{111 => codec}},
      quality: observer,
      attachment: %ConnectionAttachment{
        room_monitor: make_ref(),
        media_ingress: nil,
        room_audio_input_mode: :disabled,
        room_audio_output_mode: :full_mix
      }
    }

    for {seq, at} <- [{1, 0}, {2, 36}] do
      frame =
        Packet.new(<<0xF8, 0xFF, 0xFE>>,
          payload_type: 111,
          sequence_number: seq,
          timestamp: seq * 960,
          ssrc: 11
        )

      raw = {:ex_webrtc, self(), {:rtp, "track", nil, frame}}

      assert {:noreply, ^state} =
               Connection.handle_info(
                 {:vxpipe_webrtc_source, self(), state.source_epoch, at, raw},
                 state
               )
    end

    for {seq, gate, epoch} <- [
          {3, :source_gate, state.source_epoch},
          {4, :handoff_gate, state.source_epoch},
          {5, :none, make_ref()},
          {6, :none, state.source_epoch}
        ] do
      current = Map.put(state, gate, %{held?: true})

      frame =
        Packet.new(<<0xF8, 0xFF, 0xFE>>,
          payload_type: 111,
          sequence_number: seq,
          timestamp: seq * 960,
          ssrc: 11
        )

      raw = {:ex_webrtc, self(), {:rtp, "track", nil, frame}}

      assert {:noreply, ^current} =
               Connection.handle_info(
                 {:vxpipe_webrtc_source, self(), epoch, seq * 20 - 4, raw},
                 current
               )
    end

    reports = [{nil, report(888, 1, 48_000)}, {nil, report(123, 10, 960)}]

    assert {:noreply, ^state} =
             Connection.handle_info({:ex_webrtc, self(), {:rtcp, reports}}, state)

    Observer.finish(observer)

    assert_receive {:sample,
                    %{
                      direction: :inbound,
                      expected: 6,
                      missing: 0,
                      peak_jitter_ms: 1.0,
                      codec: :opus
                    }}

    assert_receive {:sample, %{direction: :outbound, expected: nil, peak_jitter_ms: 20.0}}
  end

  defp report(tx, seq, jitter) do
    block = %ReceptionReport{
      ssrc: tx,
      last_sequence_number: seq,
      jitter: jitter,
      total_lost: 0,
      fraction_lost: 0,
      last_sr: 0,
      delay: 0
    }

    %ReceiverReport{ssrc: 11, reports: [block]}
  end

  defp observe(profile, sender) do
    parent = self()

    Observer.start(@identity, "leg", profile, :network,
      sender: sender,
      open: fn _ -> {:ok, parent} end,
      publish: fn pid, snapshot ->
        send(pid, {:sample, snapshot})
        :ok
      end
    )
  end
end
