defmodule Vxpipe.Gateway.Media.STSInputTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.{ConnectionAttachment, STSInputHandle}
  alias Vxpipe.CallEngine.Diagnostics.ProbeCapture
  alias Vxpipe.CallEngine.MediaPolicy.Authority
  alias Vxpipe.CallEngine.Media.{AudioFrame, STSIngress}
  alias Vxpipe.CallEngine.MediaPolicy.{Effective, Enforcer, Snapshot}
  alias Vxpipe.Gateway.Media.STSInput
  alias Vxpipe.Gateway.WebRTC.Connection
  alias Vxpipe.Gateway.Telephony.{MediaBinding, MediaSession}
  alias Vxpipe.Providers.Twilio.PCMU.Codec

  for transport <- [:telephony, :webrtc] do
    @transport transport
    test "a held #{@transport} caller switches its microphone to the committed destination" do
      identity = %{
        tenant_id: "tenant",
        room_id: "handoff",
        incarnation_id: "incarnation",
        participant_id: "caller",
        connection_id: "source"
      }

      handle = STSInputHandle.new(identity, self())

      attachment = %ConnectionAttachment{
        room_monitor: make_ref(),
        media_ingress: nil,
        speech_to_speech_input: handle
      }

      [source, destination] =
        for rate <- [16_000, 24_000] do
          start_supervised!(
            {STSIngress,
             [
               source_connection: self(),
               capability: self(),
               identity: identity,
               agent_id: "agent-#{rate}",
               format: %{codec: :linear16, sample_rate: rate, channels: 1}
             ]},
            id: rate
          )
        end

      assert :ok = STSInputHandle.select(handle, source)
      {track, payload} = source_audio(@transport)
      {:ok, _output, original} = STSInput.prepare(attachment, track, nil, @transport)

      scope = %{
        attempt_id: "transfer",
        generation: 1,
        deadline_ms: System.monotonic_time(:millisecond) + 1_000
      }

      state = %{
        attachment: attachment,
        sts_input: original,
        handoff_gate: %{scope: scope, held?: true}
      }

      assert {:error, :stale_handoff} =
               STSInput.prepare_handoff(
                 state,
                 %{scope | generation: 2},
                 track,
                 destination,
                 @transport
               )

      assert {:ok, staged} =
               STSInput.prepare_handoff(state, scope, track, destination, @transport)

      assert staged.sts_input == original
      assert {:ok, ^original} = STSInput.release_handoff(staged, true)
      assert :ok = STSInputHandle.select(handle, destination)

      assert {:ok, %{ingress: ^destination, output: %{sample_rate: 24_000}} = selected} =
               STSInput.release_handoff(staged, true)

      policy = %Snapshot{
        revision: 1,
        present_participant_ids: MapSet.new(["caller", "agent-24000"]),
        effective: %Effective{
          audio_routes: :unrestricted,
          transcript_routes: :unrestricted,
          record_audio: false,
          save_transcripts: false
        }
      }

      assert :ok = Enforcer.apply(destination, policy, 500)
      assert :ok = STSIngress.open(destination)
      assert {:ok, _} = STSInput.push(attachment, frame(identity, track, payload, 12), selected)
      assert_receive {:vxpipe_sts_input, ^destination, _, %{sample_rate: 24_000, payload: pcm}, 1}
      assert byte_size(pcm) == 960
      assert {:ok, nil} = STSInput.release_handoff(staged, false)
    end
  end

  test "WebRTC prepares STS without human STT and unwraps RTP sequence numbers" do
    {attachment, ingress, identity} = input()
    track = %{track_id: "microphone", codec: :opus, sample_rate: 48_000, channels: 2}
    assert {:ok, output, prepared} = STSInput.prepare(attachment, track, nil, :webrtc)
    assert output == %{track | codec: :linear16, sample_rate: 16_000, channels: 1}
    assert {:ok, ^output, ^prepared} = STSInput.prepare(attachment, track, prepared, :webrtc)
    assert :ok = STSIngress.open(ingress)
    encoder = Membrane.Opus.Encoder.Native.create(48_000, 2, 2_048, 64_000, 3_001)
    pcm = :binary.copy(<<1_000::little-signed-16, -500::little-signed-16>>, 960)
    assert {:ok, payload} = Membrane.Opus.Encoder.Native.encode_packet(encoder, pcm, 960)
    frame = frame(identity, track, payload, 65_535)
    assert {:ok, prepared} = STSInput.push(attachment, frame, prepared)
    assert_receive {:vxpipe_sts_input, ^ingress, ref, converted, 0}
    assert converted.sequence_number == 65_535
    assert converted.sample_rate == 16_000
    assert converted.channels == 1
    assert converted.timestamp == 320
    assert byte_size(converted.payload) == 640
    ack(ingress, ref)

    assert {:ok, prepared} = STSInput.push(attachment, %{frame | sequence_number: 0}, prepared)
    assert_receive {:vxpipe_sts_input, ^ingress, ref, %{sequence_number: 65_536}, 0}
    ack(ingress, ref)
    assert {{:error, :stale_sequence}, ^prepared} = STSInput.push(attachment, frame, prepared)
    refute_received {:vxpipe_sts_input, _, _, _, _}
  end

  test "Twilio PCMU reaches its own STS input as 16 kHz mono PCM" do
    {attachment, ingress, identity} = input()
    track = %{track_id: "microphone", codec: :pcmu, sample_rate: 8_000, channels: 1}
    assert {:ok, output, prepared} = STSInput.prepare(attachment, track, nil, :telephony)
    assert output == %{track | codec: :linear16, sample_rate: 16_000}
    assert :ok = STSIngress.open(ingress)
    assert {:ok, payload} = Codec.encode(:binary.copy(<<1_000::little-signed-16>>, 160))

    assert {:ok, _prepared} =
             STSInput.push(attachment, frame(identity, track, payload, 1), prepared)

    assert_receive {:vxpipe_sts_input, ^ingress, _, converted, 0}
    assert converted.codec == :linear16
    assert converted.sample_rate == 16_000
    assert converted.timestamp == 1_920
    assert byte_size(converted.payload) == 640
  end

  test "Telnyx Opus keeps an independent mono decoder for STS" do
    {attachment, ingress, identity} = input()
    track = %{track_id: "microphone", codec: :opus, sample_rate: 16_000, channels: 1}
    assert {:ok, _output, prepared} = STSInput.prepare(attachment, track, nil, :telephony)
    assert :ok = STSIngress.open(ingress)
    encoder = Membrane.Opus.Encoder.Native.create(16_000, 1, 2_048, -1_000, 3_001)
    pcm = :binary.copy(<<1_000::little-signed-16>>, 320)
    assert {:ok, payload} = Membrane.Opus.Encoder.Native.encode_packet(encoder, pcm, 320)

    assert {:ok, _prepared} =
             STSInput.push(attachment, frame(identity, track, payload, 1), prepared)

    assert_receive {:vxpipe_sts_input, ^ingress, _, converted, 0}
    assert converted.codec == :linear16
    assert converted.sample_rate == 16_000
    assert converted.timestamp == 960
    assert byte_size(converted.payload) == 640
  end

  test "unsupported conversion and missing STS allocation fail preparation explicitly" do
    {attachment, _ingress, _identity} = input(44_100)
    track = %{track_id: "microphone", codec: :opus, sample_rate: 48_000, channels: 1}
    assert {:error, :unsupported_audio} = STSInput.prepare(attachment, track, nil, :webrtc)

    assert {:error, :speech_to_speech_unavailable} =
             STSInput.prepare(%{attachment | speech_to_speech_input: nil}, track, nil, :webrtc)
  end

  test "WebRTC connection prepares and forwards STS-only microphone input" do
    {attachment, ingress, identity} = input()
    track = %{track_id: "microphone", codec: :opus, sample_rate: 48_000, channels: 2}

    codec = %ExWebRTC.RTPCodecParameters{
      payload_type: 111,
      mime_type: "audio/opus",
      clock_rate: 48_000,
      channels: 2
    }

    state = %{
      attachment: attachment,
      speech_input: nil,
      sts_input: nil,
      peer_connection: self(),
      audio_tracks: %{"microphone" => %{111 => codec}},
      room_audio_ingress: nil,
      session:
        struct!(
          Vxpipe.Gateway.Session.Snapshot,
          Map.merge(
            Map.delete(identity, :connection_id),
            %{
              session_id: "session",
              actor_id: "actor",
              expires_at: DateTime.utc_now(),
              tool_visibility: Vxpipe.CallEngine.ResolvedCallPlan.ToolVisibility.hidden()
            }
          )
        ),
      connection_id: identity.connection_id
    }

    assert {:reply, {:ok, %{codec: :linear16}}, state} =
             Connection.handle_call({:speech_to_speech_track, track}, {self(), make_ref()}, state)

    assert :ok = STSIngress.open(ingress)
    source_epoch = make_ref()
    state = Map.merge(state, %{source_receiver: self(), source_epoch: source_epoch})
    encoder = Membrane.Opus.Encoder.Native.create(48_000, 2, 2_048, 64_000, 3_001)
    pcm = :binary.copy(<<1_000::little-signed-16, -500::little-signed-16>>, 960)
    assert {:ok, payload} = Membrane.Opus.Encoder.Native.encode_packet(encoder, pcm, 960)

    packet = %ExRTP.Packet{
      payload_type: 111,
      sequence_number: 65_535,
      timestamp: 960,
      ssrc: 123,
      payload: payload
    }

    admitted_at = System.monotonic_time(:millisecond)

    assert {:noreply, state} =
             Connection.handle_info(
               {:vxpipe_webrtc_source, self(), source_epoch, admitted_at,
                {:ex_webrtc, self(), {:rtp, "microphone", nil, packet}}},
               state
             )

    assert_receive {:vxpipe_sts_input, ^ingress, ref, first, 0}
    assert first.sequence_number == 65_535
    assert first.received_at == admitted_at
    assert first.source_epoch == source_epoch
    ack(ingress, ref)

    stale = make_ref()

    assert {:noreply, ^state} =
             Connection.handle_info(
               {:vxpipe_webrtc_source, self(), stale, admitted_at,
                {:ex_webrtc, self(), {:rtp, "microphone", nil, %{packet | sequence_number: 0}}}},
               state
             )

    refute_received {:vxpipe_sts_input, _, _, _, _}

    assert {:noreply, state} =
             Connection.handle_info(
               {:vxpipe_webrtc_source, self(), source_epoch, admitted_at,
                {:ex_webrtc, self(), {:rtp, "microphone", nil, %{packet | sequence_number: 0}}}},
               state
             )

    assert_receive {:vxpipe_sts_input, ^ingress, ref, %{sequence_number: 65_536}, 0}
    ack(ingress, ref)

    held_state = Map.put(state, :source_gate, %{held?: true})

    assert {:noreply, ^held_state} =
             Connection.handle_info(
               {:vxpipe_webrtc_source, self(), source_epoch, admitted_at,
                {:ex_webrtc, self(), {:rtp, "microphone", nil, %{packet | sequence_number: 1}}}},
               held_state
             )

    refute_received {:vxpipe_sts_input, ^ingress, _, _, _}
  end

  test "telephony session keeps STS-only delivery live across policy denial" do
    {attachment, ingress, identity} = input()
    track = %{track_id: "microphone", codec: :pcmu, sample_rate: 8_000, channels: 1}

    binding =
      struct!(
        MediaBinding,
        Map.merge(identity, %{
          provider: :twilio,
          service_id: "test",
          ingress_key: "test",
          call_id: "call",
          provider_connection_id: "provider-connection",
          provider_call_control_id: "control",
          provider_call_leg_id: "leg",
          provider_call_session_id: nil,
          client_state_leg_id: identity.connection_id,
          leg: self()
        })
        |> Map.delete(:connection_id)
      )

    state = %{
      attachment: attachment,
      binding: binding,
      speech_normalizer: nil,
      source_gate: nil,
      sts_input: nil,
      room_audio_ingress: nil,
      engine: Vxpipe.CallEngine,
      socket_owner: self(),
      stream_id: "microphone"
    }

    assert {:reply, {:ok, %{codec: :linear16}}, state} =
             MediaSession.handle_call(
               {:speech_to_speech_track, track},
               {self(), make_ref()},
               state
             )

    assert :ok = STSIngress.open(ingress)
    assert {:ok, payload} = Codec.encode(:binary.copy(<<1_000::little-signed-16>>, 160))
    admitted_at = System.monotonic_time(:millisecond) - 10
    source_epoch = make_ref()

    event =
      struct!(Vxpipe.CallEngine.Telephony.Event, %{
        kind: :media,
        stream_id: "microphone",
        provider: :twilio,
        provider_call_control_id: "control",
        media: %Vxpipe.CallEngine.Telephony.MediaPacket{
          codec: :pcmu,
          sample_rate: 8_000,
          channels: 1,
          sequence_number: 1,
          timestamp: 160,
          payload: payload,
          received_at: admitted_at,
          source_epoch: source_epoch
        }
      })

    assert {:reply, :ok, state} = MediaSession.handle_call({:event, self(), event}, nil, state)
    assert_receive {:vxpipe_sts_input, ^ingress, ref, converted, 0}
    assert converted.sample_rate == 16_000
    assert converted.received_at == admitted_at
    assert converted.source_epoch == source_epoch
    ack(ingress, ref)

    denied = %Snapshot{
      revision: 1,
      present_participant_ids: MapSet.new(["caller", "agent"]),
      effective: %Effective{
        audio_routes: %{},
        transcript_routes: :unrestricted,
        record_audio: false,
        save_transcripts: false
      }
    }

    assert :ok = Enforcer.apply(ingress, denied, 500)
    event = %{event | media: %{event.media | sequence_number: 2}}
    assert {:reply, :ok, state} = MediaSession.handle_call({:event, self(), event}, nil, state)
    refute_received {:vxpipe_sts_input, _, _, _, _}

    assert :ok =
             Enforcer.apply(
               ingress,
               %{
                 denied
                 | revision: 2,
                   effective: %{denied.effective | audio_routes: :unrestricted}
               },
               500
             )

    event = %{event | media: %{event.media | sequence_number: 3}}
    assert {:reply, :ok, _state} = MediaSession.handle_call({:event, self(), event}, nil, state)
    assert_receive {:vxpipe_sts_input, ^ingress, ref, %{sequence_number: 3}, 2}
    ack(ingress, ref)
  end

  test "STS candidate handoff needs the destination's private ingress before media preparation" do
    assert {:error, :speech_to_speech_unavailable} =
             Vxpipe.Gateway.Media.ConnectionReadiness.prepare_candidate(
               %{},
               %{},
               %{speech_to_speech?: true},
               []
             )
  end

  for transport <- [:webrtc, :telephony], native_rate <- [16000, 24000] do
    @tag :probe_normalization
    test "#{transport} records one normalized window for simultaneous #{native_rate} Hz native speech and caller recognition" do
      {attachment, sts, identity} = input(unquote(native_rate))
      epoch = make_ref()
      probe = open_probe(unquote(transport), identity, epoch)

      stt =
        start_supervised!(
          {Vxpipe.CallEngine.Media.Ingress,
           Map.to_list(identity) ++
             [
               capability: self(),
               maximum_age_ms: 1000,
               maximum_bytes: 4096,
               maximum_frames: 5,
               maximum_consecutive_overflows: 3
             ]}
        )

      attachment = %{attachment | media_ingress: stt}
      {track, payload} = source_audio(unquote(transport))
      {:ok, _, prepared} = STSInput.prepare(attachment, track, nil, unquote(transport))
      :ok = STSIngress.open(sts)
      deliver = delivery(unquote(transport), attachment, identity, track, payload, epoch)

      {expected, _} =
        Enum.map_reduce([1, 2], prepared, fn n, input ->
          assert {:ok, updated} = deliver.(n, input)
          assert_receive {:vxpipe_sts_input, ^sts, sts_ref, native, 0}

          assert_receive {:vxpipe_stt_audio, ^stt, stt_ref,
                          %{sample_rate: 16000, sequence_number: ^n}, nil}

          ack(sts, sts_ref)
          send(stt, {:vxpipe_stt_audio_result, self(), stt_ref, n, :ok})
          _ = :sys.get_state(stt)
          {native.payload, updated}
        end)

      {:ok, report} = ProbeCapture.evidence(probe, recording: true)
      stage = Enum.find(report.stages, &(&1.stage == "normalized_input"))
      assert stage.frames == 2
      assert [first, second] = stage.windows
      assert first.sequence == 1 and second.sequence == 2
      assert first.rate == unquote(native_rate) and first.rate == second.rate
      assert second.timestamp - first.timestamp == div(first.clock_rate, 50)
      assert Enum.map(stage.windows, &Base.decode64!(&1.data_b64)) == expected
      :ok = ProbeCapture.close(probe)
    end
  end

  defp open_probe(transport, identity, epoch) do
    base = Vxpipe.Gateway.PhoneTransferScenario.compile_plan()

    participants =
      base.participants
      |> Map.update!(base.entry_caller, &%{&1 | participant_id: identity.participant_id})
      |> Map.update!(base.entry_receiver, &%{&1 | participant_id: "agent"})

    plan = %{
      base
      | transport: if(transport == :telephony, do: :telephony, else: :web),
        tenant_id: identity.tenant_id,
        room_id: identity.room_id,
        diagnostic: true,
        participants: participants,
        media_policy: %{base.media_policy | record_audio: true}
    }

    authority =
      [plan: plan, incarnation_id: identity.incarnation_id]
      |> Authority.child_spec()
      |> Map.put(:significant, false)
      |> start_supervised!()

    {:ok, _} = Authority.admit(authority, "agent")
    {:ok, _} = Authority.admit(authority, identity.participant_id)

    scope = %{
      tenant_key: identity.tenant_id,
      room_id: identity.room_id,
      incarnation_id: identity.incarnation_id,
      call_id: plan.call_id,
      participant_id: identity.participant_id,
      agent_id: "agent",
      owner: self(),
      ttl_ms: 60000,
      recording: true
    }

    case transport do
      :telephony ->
        {:ok, probe} = ProbeCapture.open(Map.put(scope, :connection_id, identity.connection_id))
        probe

      :webrtc ->
        {:ok, probe} = ProbeCapture.open(scope)
        assert :ok = ProbeCapture.bind(identity, identity.connection_id, epoch)
        probe
    end
  end

  for transport <- [:webrtc, :telephony], blocked <- [:stt, :sts] do
    test "#{transport} continues the other input when #{blocked} exhausts its delivery credit" do
      {attachment, sts, identity} = input(16_000, maximum_frames: 1)

      stt =
        start_supervised!(
          {Vxpipe.CallEngine.Media.Ingress,
           Map.to_list(identity) ++
             [
               capability: self(),
               maximum_age_ms: 1_000,
               maximum_bytes: 4_096,
               maximum_frames: 1,
               maximum_consecutive_overflows: 3
             ]}
        )

      attachment = %{attachment | media_ingress: stt}
      {track, payload} = source_audio(unquote(transport))

      assert {:ok, _output, prepared} =
               STSInput.prepare(attachment, track, nil, unquote(transport))

      assert :ok = STSIngress.open(sts)
      deliver = delivery(unquote(transport), attachment, identity, track, payload)
      assert {:ok, prepared} = deliver.(1, prepared)
      assert_receive {:vxpipe_sts_input, ^sts, sts_ref, %{sequence_number: 1}, 0}
      assert_receive {:vxpipe_stt_audio, ^stt, stt_ref, %{sequence_number: 1}, nil}

      case unquote(blocked) do
        :stt ->
          ack(sts, sts_ref)
          assert {:ok, _prepared} = deliver.(2, prepared)
          assert_receive {:vxpipe_sts_input, ^sts, sts_ref, %{sequence_number: 2}, 0}
          ack(sts, sts_ref)
          refute_received {:vxpipe_stt_audio, ^stt, _, %{sequence_number: 2}, _}

        :sts ->
          send(stt, {:vxpipe_stt_audio_result, self(), stt_ref, 1, :ok})
          _ = :sys.get_state(stt)
          assert {:ok, _prepared} = deliver.(2, prepared)
          assert_receive {:vxpipe_stt_audio, ^stt, _, %{sequence_number: 2}, nil}
          assert %{dropped: 1, in_flight?: true} = STSIngress.stats(sts)
          ack(sts, sts_ref)
          refute_received {:vxpipe_sts_input, ^sts, _, %{sequence_number: 2}, _}
      end
    end
  end

  for transport <- [:webrtc, :telephony] do
    test "#{transport} keeps caller transcription when the STS allocation is retired" do
      {attachment, sts, identity} = input(16_000)

      stt =
        start_supervised!(
          {Vxpipe.CallEngine.Media.Ingress,
           Map.to_list(identity) ++
             [
               capability: self(),
               maximum_age_ms: 1_000,
               maximum_bytes: 4_096,
               maximum_frames: 5,
               maximum_consecutive_overflows: 3
             ]}
        )

      attachment = %{attachment | media_ingress: stt}
      {track, payload} = source_audio(unquote(transport))

      assert {:ok, _output, prepared} =
               STSInput.prepare(attachment, track, nil, unquote(transport))

      assert :ok = STSIngress.open(sts)

      # The room retires the STS allocation during a policy/transfer/recovery
      # window; caller audio keeps arriving.
      monitor = Process.monitor(sts)
      stop_supervised!(STSIngress)
      assert_receive {:DOWN, ^monitor, :process, ^sts, _reason}

      deliver = delivery(unquote(transport), attachment, identity, track, payload)

      assert {:ok, _prepared} = deliver.(1, prepared)
      assert_receive {:vxpipe_stt_audio, ^stt, _ref, %{sequence_number: 1}, nil}
    end
  end

  defp delivery(transport, attachment, identity, track, payload, epoch \\ nil)

  defp delivery(:telephony, attachment, identity, track, payload, epoch) do
    fn sequence, input ->
      caller = %{
        frame(identity, track, payload, sequence)
        | source_epoch: epoch,
          timestamp: sequence * 20
      }

      if epoch, do: ProbeCapture.offer(:caller_rtp, %{caller | timestamp: sequence * 160})

      Vxpipe.Gateway.Telephony.IncomingAudio.deliver(
        Vxpipe.CallEngine,
        attachment,
        nil,
        caller,
        :pcmu_to_pcm16,
        input
      )
    end
  end

  defp delivery(:webrtc, attachment, identity, track, payload, epoch) do
    assert {:ok, _output, speech_input} =
             Vxpipe.Gateway.WebRTC.SpeechInput.configure(
               track,
               %{codec: :linear16, sample_rate: 16_000, channels: 1}
             )

    codec = %ExWebRTC.RTPCodecParameters{
      payload_type: 111,
      mime_type: "audio/opus",
      clock_rate: 48_000,
      channels: 2
    }

    session =
      struct!(
        Vxpipe.Gateway.Session.Snapshot,
        Map.merge(
          Map.delete(identity, :connection_id),
          %{
            session_id: "session",
            actor_id: "actor",
            expires_at: DateTime.utc_now(),
            tool_visibility: Vxpipe.CallEngine.ResolvedCallPlan.ToolVisibility.hidden()
          }
        )
      )

    fn sequence, input ->
      packet = %ExRTP.Packet{
        payload_type: 111,
        sequence_number: sequence,
        timestamp: 960 * sequence,
        ssrc: 123,
        payload: payload
      }

      Vxpipe.Gateway.WebRTC.IncomingAudio.forward(codec, track.track_id, packet,
        session: session,
        connection_id: identity.connection_id,
        attachment: attachment,
        speech_input: speech_input,
        sts_input: input,
        source_epoch: epoch,
        received_at: System.monotonic_time(:millisecond)
      )
    end
  end

  defp source_audio(:webrtc) do
    encoder = Membrane.Opus.Encoder.Native.create(48_000, 2, 2_048, 64_000, 3_001)
    pcm = :binary.copy(<<1_000::little-signed-16, -500::little-signed-16>>, 960)
    assert {:ok, payload} = Membrane.Opus.Encoder.Native.encode_packet(encoder, pcm, 960)
    {%{track_id: "microphone", codec: :opus, sample_rate: 48_000, channels: 2}, payload}
  end

  defp source_audio(:telephony) do
    assert {:ok, payload} = Codec.encode(:binary.copy(<<1_000::little-signed-16>>, 160))
    {%{track_id: "microphone", codec: :pcmu, sample_rate: 8_000, channels: 1}, payload}
  end

  defp input(rate \\ 16_000, limits \\ []) do
    identity = %{
      tenant_id: "tenant",
      room_id: "room",
      incarnation_id: "input-#{System.unique_integer([:positive])}",
      participant_id: "caller",
      connection_id: "connection-#{System.unique_integer([:positive])}"
    }

    handle = STSInputHandle.new(identity, self())

    ingress =
      start_supervised!(
        {STSIngress,
         [
           name: STSInputHandle.address(handle),
           source_connection: self(),
           capability: self(),
           identity: identity,
           agent_id: "agent",
           format: %{codec: :linear16, sample_rate: rate, channels: 1}
         ] ++ limits}
      )

    policy = %Snapshot{
      revision: 0,
      present_participant_ids: MapSet.new(["caller", "agent"]),
      effective: %Effective{
        audio_routes: :unrestricted,
        transcript_routes: :unrestricted,
        record_audio: false,
        save_transcripts: false
      }
    }

    assert :ok = Enforcer.apply(ingress, policy, 500)

    attachment = %ConnectionAttachment{
      room_monitor: make_ref(),
      media_ingress: nil,
      connection: self(),
      speech_to_speech_input: handle,
      room_audio_input_mode: :enabled
    }

    {attachment, ingress, identity}
  end

  defp frame(identity, track, payload, sequence) do
    struct!(
      AudioFrame,
      Map.merge(
        identity,
        Map.merge(track, %{
          payload: payload,
          sequence_number: sequence,
          timestamp: 960,
          received_at: System.monotonic_time(:millisecond)
        })
      )
    )
  end

  defp ack(ingress, ref) do
    send(ingress, {:vxpipe_sts_input_result, self(), ref, :ok})
    assert %{in_flight?: false} = STSIngress.stats(ingress)
  end
end
