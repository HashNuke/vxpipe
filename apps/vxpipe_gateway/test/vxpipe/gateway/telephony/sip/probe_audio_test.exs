defmodule Vxpipe.Gateway.Telephony.SIP.ProbeAudioTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.Diagnostics.ProbeCapture
  alias Vxpipe.CallEngine.Media.AudioFrame
  alias Vxpipe.CallEngine.MediaPolicy.Authority
  alias Vxpipe.Gateway.Media.AudioOutput.{Delivery, State}
  alias Vxpipe.Gateway.Media.PlaybackFrame
  alias Vxpipe.Gateway.PhoneTransferScenario
  alias Vxpipe.Gateway.Telephony.IncomingAudio
  alias Vxpipe.Gateway.Telephony.SIP.{Output, ProbeAudio, RTP}
  alias Vxpipe.Providers.Twilio.AudioOutputPipeline

  setup do
    base = PhoneTransferScenario.compile_plan()

    plan = %{
      base
      | transport: :telephony,
        diagnostic: true,
        media_policy: %{base.media_policy | record_audio: true}
    }

    caller = Map.fetch!(plan.participants, plan.entry_caller).participant_id
    agent = Map.fetch!(plan.participants, plan.entry_receiver).participant_id
    inc = "inc-#{System.unique_integer([:positive])}"

    authority =
      [plan: plan, incarnation_id: inc]
      |> Authority.child_spec()
      |> Map.put(:significant, false)
      |> start_supervised!()

    {:ok, _} = Authority.admit(authority, caller)
    {:ok, _} = Authority.admit(authority, agent)

    binding = %{
      tenant_id: plan.tenant_id,
      room_id: plan.room_id,
      incarnation_id: inc,
      participant_id: caller,
      provider: :asterisk,
      client_state_leg_id: "sip-leg"
    }

    {:ok, handle} =
      ProbeCapture.open(%{
        tenant_key: plan.tenant_id,
        room_id: plan.room_id,
        call_id: plan.call_id,
        incarnation_id: inc,
        participant_id: caller,
        agent_id: agent,
        connection_id: "sip-leg",
        recording: true,
        owner: self(),
        ttl_ms: 60_000
      })

    %{binding: binding, agent: agent, handle: handle, source: make_ref()}
  end

  test "G722 wire evidence separates audio samples and clock ticks", c do
    packet = %{
      sequence_number: 1,
      payload: <<0::1280>>,
      codec: :g722,
      sample_rate: 16000,
      channels: 1
    }

    ProbeAudio.received(c.binding, nil, c.source, c.source, packet, %{timestamp: 160, elapsed: 0})

    assert [%{codec: "g722", rate: 16000, clock_rate: 8000, samples: 320, stream_start: true}] =
             windows(c, "caller_rtp")
  end

  test "SIP wideband evidence keeps 20ms when speech is resampled to 24 kHz", c do
    packet = %{
      sequence_number: 1,
      payload: <<0::1280>>,
      codec: :g722,
      sample_rate: 16000,
      channels: 1
    }

    ProbeAudio.received(c.binding, nil, c.source, c.source, packet, %{timestamp: 160, elapsed: 20})

    assert [%{stream_start: false}] = windows(c, "caller_rtp")

    for n <- [1, 2] do
      input =
        struct!(
          AudioFrame,
          Map.merge(
            Map.take(c.binding, [:tenant_id, :room_id, :incarnation_id, :participant_id]),
            %{
              codec: :linear16,
              channels: 1,
              sample_rate: 16000,
              payload: <<0::5120>>,
              sequence_number: n,
              timestamp: n * 20,
              source_epoch: c.source,
              track_id: "sip",
              connection_id: "sip-leg",
              received_at: n * 20
            }
          )
        )

      assert {:ok, _} = IncomingAudio.speech_frame(input, {:wideband_pcm, 24000})
    end

    assert [%{timestamp: a, clock_rate: rate, samples: 480}, %{timestamp: b}] =
             windows(c, "normalized_input")

    assert (b - a) * 50 == rate
  end

  test "only admitted source packets retain the RTP clock and normalized mono audio", c do
    pcmu = :binary.copy(<<42>>, 160)

    packet = %{
      sequence_number: 65_538,
      payload: pcmu,
      codec: :pcmu,
      channels: 1,
      sample_rate: 8000,
      timestamp: 20
    }

    rtp = %{timestamp: 4_294_967_400}
    ProbeAudio.received(c.binding, %{held?: true}, c.source, c.source, packet, rtp)
    ProbeAudio.received(c.binding, nil, c.source, make_ref(), packet, rtp)

    ProbeAudio.received(
      %{c.binding | client_state_leg_id: "other"},
      nil,
      c.source,
      c.source,
      packet,
      rtp
    )

    ProbeAudio.received(c.binding, nil, c.source, c.source, packet, rtp)

    assert [%{codec: "pcmu", clock_rate: 8000, timestamp: 104, sequence: 2, data_b64: raw}] =
             windows(c, "caller_rtp")

    assert Base.decode64!(raw) == pcmu

    frame =
      struct!(
        AudioFrame,
        Map.merge(
          packet,
          Map.merge(
            Map.take(c.binding, [:tenant_id, :room_id, :incarnation_id, :participant_id]),
            %{source_epoch: c.source, track_id: "sip", connection_id: "sip-leg", received_at: 21}
          )
        )
      )

    {:ok, converted} = IncomingAudio.speech_frame(frame, :pcmu_to_pcm16)

    {:ok, next} =
      IncomingAudio.speech_frame(
        %{frame | timestamp: 40, sequence_number: 65_539},
        :pcmu_to_pcm16
      )

    for item <- [converted, next],
        stage <- [:stt_accepted, :native_accepted],
        do: ProbeCapture.offer(stage, item)

    for name <- ~w(normalized_input stt_accepted native_accepted) do
      assert [
               %{codec: "s16le", rate: 16000, clock_rate: 2000, timestamp: 40, samples: 320},
               %{clock_rate: 2000, timestamp: 80}
             ] = windows(c, name)
    end

    [%{data_b64: pcm} | _] = windows(c, "normalized_input")
    assert Base.decode64!(pcm) == converted.payload
  end

  test "post-UDP evidence pairs only direct conversation PCM with the exact PCMU payload", c do
    id = c.binding.incarnation_id

    opts = [
      room_format: %{sample_rate: 48000, frame_samples: 960, channels: 1},
      pipeline_id: id,
      owner: self(),
      socket_owner: self(),
      stream_id: "sip",
      connection_id: "sip-leg",
      pipeline: Output,
      pipeline_supervisor: __MODULE__,
      tenant_id: c.binding.tenant_id,
      room_id: c.binding.room_id,
      incarnation_id: id,
      participant_id: c.binding.participant_id
    ]

    start_supervised!(
      {AudioOutputPipeline,
       Keyword.put(opts, :sink_module, Vxpipe.Gateway.Telephony.SIP.MediaSink)}
    )

    assert_receive {:vxpipe_audio_output_pipeline_ready, ^id}, 2000
    base = State.new(opts)

    for {scope, n} <- [private: 0, mixed: 1, conversation: 2] do
      current =
        Map.merge(c.binding, %{
          audio_scope: scope,
          origin: :participant,
          source_participant_id: c.agent,
          channels: 1,
          sample_rate: 48000
        })

      pcm = :binary.copy(<<42, 0>>, 960)

      frame = %PlaybackFrame{
        sequence_number: n,
        timestamp: n * 960,
        sample_rate: 48000,
        payload: pcm
      }

      {:ok, _} =
        Delivery.drain(%{
          base
          | current: current,
            pipeline_id: id,
            pipeline_ready?: true,
            queue: :queue.from_list([frame])
        })

      if scope == :conversation do
        assert_receive {:sip_audio, "sip", pcmu, reference}, 2000
        assert is_reference(reference)
        assert windows(c, "egress_pcm") == []
        {raw, _} = RTP.encode(RTP.new(%{}), pcmu)
        {:ok, packet} = ExRTP.Packet.decode(raw)
        staff = %{c.binding | participant_id: "staff", client_state_leg_id: "staff-leg"}
        ProbeAudio.sent(staff, nil, raw, :ok, true)
        ProbeAudio.sent(staff, reference, raw, :ok, false)
        ProbeAudio.sent(c.binding, reference, raw, :error)
        assert windows(c, "egress_rtp") == []
        ProbeAudio.sent(c.binding, reference, raw, :ok)
        ProbeAudio.sent(c.binding, reference, raw, :ok)

        assert [
                 %{
                   codec: "pcmu",
                   clock_rate: 8000,
                   timestamp: stamp,
                   sequence: sequence,
                   data_b64: bytes
                 }
               ] =
                 windows(c, "egress_rtp")

        assert stamp == packet.timestamp and sequence == packet.sequence_number
        assert Base.decode64!(bytes) == pcmu

        assert [
                 %{
                   codec: "s16le",
                   rate: 48000,
                   clock_rate: 8000,
                   timestamp: ^stamp,
                   sequence: ^sequence,
                   data_b64: data
                 }
               ] =
                 windows(c, "egress_pcm")

        assert Base.decode64!(data) == pcm
      else
        assert_receive {:sip_audio, "sip", _}, 2000
      end
    end
  end

  defp windows(c, name) do
    {:ok, report} = ProbeCapture.evidence(c.handle, recording: true)
    Enum.find(report.stages, &(&1.stage == name)).windows
  end
end
