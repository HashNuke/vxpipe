defmodule Vxpipe.Gateway.WebRTC.ProbeAudioTest do
  use ExUnit.Case, async: true
  alias ExRTP.Packet
  alias ExWebRTC.RTPCodecParameters
  alias Vxpipe.CallEngine.ConnectionAttachment
  alias Vxpipe.CallEngine.Diagnostics.ProbeCapture
  alias Vxpipe.CallEngine.Media.AudioOutputFrame
  alias Vxpipe.CallEngine.MediaPolicy.Authority
  alias Vxpipe.CallEngine.ResolvedCallPlan.ToolVisibility
  alias Vxpipe.Gateway.{PhoneTransferScenario, TestOpusEncoder}
  alias Vxpipe.Gateway.Session.Snapshot
  alias Vxpipe.Gateway.WebRTC.{AudioEgress, IncomingAudio}

  setup do
    base = PhoneTransferScenario.compile_plan()
    plan = %{base | diagnostic: true, media_policy: %{base.media_policy | record_audio: true}}
    caller = Map.fetch!(plan.participants, plan.entry_caller).participant_id
    agent = Map.fetch!(plan.participants, plan.entry_receiver).participant_id
    incarnation = "inc-#{System.unique_integer([:positive])}"

    authority =
      [plan: plan, incarnation_id: incarnation]
      |> Authority.child_spec()
      |> Map.put(:significant, false)
      |> start_supervised!()

    {:ok, _} = Authority.admit(authority, agent)
    {:ok, _} = Authority.admit(authority, caller)

    {:ok, handle} =
      ProbeCapture.open(%{
        tenant_key: plan.tenant_id,
        call_id: plan.call_id,
        room_id: plan.room_id,
        incarnation_id: incarnation,
        participant_id: caller,
        agent_id: agent,
        owner: self(),
        recording: true,
        ttl_ms: 60_000
      })

    session = %Snapshot{
      tenant_id: plan.tenant_id,
      room_id: plan.room_id,
      incarnation_id: incarnation,
      participant_id: caller,
      actor_id: plan.actor_id,
      session_id: "session",
      tool_visibility: ToolVisibility.hidden(),
      expires_at: ~U[2030-01-01 00:00:00Z]
    }

    epoch = make_ref()
    assert :ok = ProbeCapture.bind(session, "web", epoch)
    %{handle: handle, session: session, epoch: epoch, agent: agent}
  end

  test "an admitted input keeps actual encoded bytes and RTP coordinates before any conversion",
       c do
    codec = %RTPCodecParameters{
      payload_type: 111,
      mime_type: "audio/opus",
      clock_rate: 48000,
      channels: 2
    }

    packet = %Packet{
      payload_type: 111,
      sequence_number: 496,
      timestamp: 960,
      ssrc: 2,
      payload: <<0xF8, 0xFF, 0xFE>>
    }

    attachment = %ConnectionAttachment{
      room_monitor: make_ref(),
      media_ingress: nil,
      room_audio_input_mode: :enabled
    }

    IncomingAudio.forward(codec, "inbound", packet,
      session: c.session,
      connection_id: "web",
      attachment: attachment,
      source_epoch: c.epoch,
      received_at: System.monotonic_time(:millisecond)
    )

    assert [
             %{
               codec: "opus",
               rate: 48000,
               clock_rate: 48000,
               channels: 1,
               sequence: 496,
               timestamp: 960,
               samples: 960,
               data_b64: encoded
             }
           ] = windows(c, "caller_rtp")

    assert Base.decode64!(encoded) == packet.payload
  end

  test "normalized speech keeps the decoded PCM separate from its encoded payload", c do
    codec = %RTPCodecParameters{
      payload_type: 111,
      mime_type: "audio/opus",
      clock_rate: 48000,
      channels: 2
    }

    packet = %Packet{
      payload_type: 111,
      sequence_number: 1,
      timestamp: 960,
      ssrc: 2,
      payload: <<0xF8, 0xFF, 0xFE>>
    }

    {:ok, frame} =
      Vxpipe.Gateway.WebRTC.AudioFrame.from_rtp(c.session, "web", "input", codec, packet, 1)

    track = %{track_id: "input", codec: :opus, sample_rate: 48000, channels: 2}

    {:ok, _, input} =
      Vxpipe.Gateway.WebRTC.SpeechInput.configure(track, %{
        codec: :opus,
        sample_rate: 48000,
        channels: 1
      })

    {:ok, normalized} =
      Vxpipe.Gateway.WebRTC.SpeechInput.frame(%{frame | source_epoch: c.epoch}, input)

    assert [%{codec: "s16le", data_b64: samples}] = windows(c, "normalized_input")
    assert Base.decode64!(samples) == normalized.activity_pcm.payload
    assert windows(c, "stt_accepted") == []

    {:ok, _, input} =
      Vxpipe.Gateway.WebRTC.SpeechInput.configure(track, %{
        codec: :linear16,
        sample_rate: 16000,
        channels: 1
      })

    {:ok, remapped} =
      Vxpipe.Gateway.WebRTC.SpeechInput.frame(%{frame | source_epoch: c.epoch}, input)

    assert :ok = ProbeCapture.offer(:stt_accepted, remapped)
    assert [_, %{clock_rate: 48000, rate: 16000, timestamp: 960}] = windows(c, "normalized_input")
    assert [%{clock_rate: 16000, rate: 16000, timestamp: 320}] = windows(c, "stt_accepted")
  end

  for scope <- [:conversation, :mixed, :private] do
    @scope scope
    test "RTP handoff and original PCM honor #{scope} audio scope", c do
      egress =
        start_supervised!(
          {AudioEgress,
           room_format: %{sample_rate: 48000, frame_samples: 960, channels: 1},
           tenant_id: c.session.tenant_id,
           room_id: c.session.room_id,
           incarnation_id: c.session.incarnation_id,
           participant_id: c.session.participant_id,
           connection_id: "web",
           peer_connection: self(),
           track_id: "outbound",
           encoder: {TestOpusEncoder, [observer: self()]},
           send_rtp: fn _, _, _ -> :ok end}
        )

      frame = %AudioOutputFrame{
        tenant_id: c.session.tenant_id,
        room_id: c.session.room_id,
        incarnation_id: c.session.incarnation_id,
        participant_id: c.agent,
        connection_id: "web",
        command_id: "cmd",
        correlation_id: "response",
        codec: :linear16,
        sample_rate: 48000,
        channels: 1,
        byte_order: :little,
        payload: :binary.copy(<<42, 0>>, 960),
        audio_scope: @scope,
        reply_to: self()
      }

      assert :ok = GenServer.call(egress, {:vxpipe_audio_output, frame})
      assert_receive {:vxpipe_audio_playback, ^egress, _, :started}

      if @scope == :conversation do
        assert [%{data_b64: pcm, sequence: 0, timestamp: 0}] = windows(c, "egress_pcm")
        assert Base.decode64!(pcm) == frame.payload
        assert [%{data_b64: packet, sequence: 0, timestamp: 0}] = windows(c, "egress_rtp")
        assert Base.decode64!(packet) == <<0xF8, 0xFF, 0xFE>>
      else
        assert windows(c, "egress_pcm") == []
        assert windows(c, "egress_rtp") == []
      end
    end
  end

  defp windows(c, name) do
    {:ok, report} = ProbeCapture.evidence(c.handle, recording: true)
    Enum.find(report.stages, &(&1.stage == name)).windows
  end
end
