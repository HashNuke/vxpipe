defmodule Vxpipe.CallEngine.Media.IngressTest do
  use ExUnit.Case, async: true

  @moduletag capture_log: true

  alias Vxpipe.CallEngine.Capability.SpeechToText
  alias Vxpipe.CallEngine.Media.{AudioFrame, Ingress}
  alias Vxpipe.CallEngine.MediaPolicy.{Effective, Enforcer, Snapshot}
  alias Vxpipe.Providers.Deepgram.Flux
  alias Vxpipe.Providers.Deepgram.STTSession, as: FluxSession
  alias Vxpipe.CallEngine.Speech.CapabilityTree
  alias Vxpipe.CallEngine.TestSpeechToTextTransport

  @identity [
    tenant_id: "tenant-demo",
    room_id: "room-demo",
    incarnation_id: "rinc-demo",
    participant_id: "part-human",
    connection_id: "conn-demo"
  ]

  @track %{track_id: "track-audio", codec: :opus, sample_rate: 48_000, channels: 1}

  test "endpoint barrier covers admitted frames, including drops, and excludes later packets" do
    ingress = start_ingress(self())
    :ok = Ingress.push(ingress, audio_frame(8, <<1>>))
    assert_receive {:vxpipe_stt_audio, ^ingress, first, _, _}
    :ok = Ingress.push(ingress, audio_frame(2, <<2, 3>>))
    token = make_ref()
    send(ingress, {:stt_endpoint_barrier, self(), token})
    :ok = Ingress.push(ingress, audio_frame(1, <<4>>))
    send(ingress, {:vxpipe_stt_audio_result, self(), first, 8, :ok})
    assert_receive {:vxpipe_stt_audio, ^ingress, second, _, _}
    refute_received {:stt_endpoint_drained, ^token}
    send(ingress, {:vxpipe_stt_audio_result, self(), second, 2, {:error, :policy_denied}})
    assert_receive {:stt_endpoint_drained, ^token}
    assert_receive {:vxpipe_stt_audio, ^ingress, _, %{sequence_number: 1}, _}
  end

  test "closing the source resolves the old barrier before new admission" do
    ingress = start_ingress(self())
    :ok = Ingress.push(ingress, audio_frame(1, <<7>>))
    assert_receive {:vxpipe_stt_audio, ^ingress, _, _, _}
    token = make_ref()
    send(ingress, {:stt_endpoint_barrier, self(), token})
    :ok = Ingress.close(ingress)
    assert_receive {:stt_endpoint_drained, ^token}
    :ok = Ingress.open(ingress)
    :ok = Ingress.push(ingress, audio_frame(1, <<8>>))
    assert_receive {:vxpipe_stt_audio, ^ingress, _, %{payload: <<8>>}, _}
  end

  test "prepares the STT handoff before microphone release without replaying held audio" do
    {capability, transport} = start_capability()
    ingress = start_ingress(capability, input_admission: :closed)
    policy = snapshot(0, ["part-human"], %{}, true)
    assert :ok = Enforcer.apply(capability, policy, 500)
    assert :ok = Enforcer.apply(ingress, policy, 500)
    assert {:ok, _unbound, :preparing} = Ingress.readiness(ingress)
    assert :ok = Ingress.prepare_track(ingress, @track)
    assert {:ok, resource, :preparing} = Ingress.readiness(ingress)

    connect_transport(capability, transport)
    assert {:ok, ^resource, :ready} = Ingress.readiness(ingress)
    assert {:ok, [^resource, stt]} = Ingress.readiness_resources(ingress)
    assert stt.instance == capability
    assert stt.kind == :speech_to_text
    assert resource.policy_interval == stt.policy_interval
    assert :ok = Ingress.prepare_track(ingress, @track)
    assert :ok = Ingress.push(ingress, audio_frame(1, <<1>>))
    assert :ok = Ingress.open(ingress)
    assert {:ok, ^resource, :ready} = Ingress.readiness(ingress)

    assert {:error, :wrong_track} =
             Ingress.push(ingress, audio_frame(2, <<2>>, track_id: "other"))

    assert {:error, :unsupported_audio} =
             Ingress.push(ingress, audio_frame(3, <<3>>, codec: :linear16))

    assert :ok = Ingress.push(ingress, audio_frame(4, <<4>>))
    assert_receive {:test_stt_audio, ^transport, <<4>>}
    assert_receive {:vxpipe_media_ingress, ^ingress, {:delivered, 4}}
    refute_receive {:test_stt_audio, ^transport, <<1>>}
    assert {:ok, ^resource, :ready} = Ingress.readiness(ingress)
  end

  test "rejects invalid and incompatible preparations without pinning a track" do
    {capability, _transport} = start_capability()
    ingress = start_ingress(capability)

    assert {:error, :invalid_track} =
             Ingress.prepare_track(ingress, %{track_id: "missing-format"})

    assert {:error, :invalid_track} = Ingress.prepare_track(ingress, %{@track | channels: 0})

    assert {:error, :unsupported_audio} =
             Ingress.prepare_track(ingress, %{@track | codec: :linear16})

    assert {:error, :unsupported_audio} =
             Ingress.prepare_track(ingress, %{@track | sample_rate: 16_000})

    assert :ok = Ingress.prepare_track(ingress, @track)
    assert {:error, :wrong_track} = Ingress.prepare_track(ingress, %{@track | track_id: "other"})

    assert {:error, :track_already_prepared} =
             Ingress.prepare_track(ingress, %{@track | channels: 2})
  end

  test "does not prepare a provider belonging to another room incarnation" do
    {capability, _transport} = start_capability()
    ingress = start_ingress(capability, incarnation_id: "rinc-other")
    assert {:error, :wrong_connection} = Ingress.prepare_track(ingress, @track)
    assert {:ok, _resource, :failed} = Ingress.readiness(ingress)
  end

  test "preserves readiness bindings and queued work across unrelated policy changes" do
    {capability, transport} = start_capability(send_mode: :manual)
    ingress = start_ingress(capability, maximum_frames: 1)
    policy = snapshot(0, ["part-human"], %{}, true)
    assert :ok = Enforcer.apply(capability, policy, 500)
    assert :ok = Enforcer.apply(ingress, policy, 500)
    connect_transport(capability, transport)
    assert :ok = Ingress.prepare_track(ingress, @track)
    assert {:ok, resource, :ready} = Ingress.readiness(ingress)
    assert :ok = Ingress.push(ingress, audio_frame(1, <<1>>))
    assert_receive {:test_stt_audio, ^transport, <<1>>}
    assert :ok = Ingress.prepare_track(ingress, @track)
    # The provider is deliberately busy until its send is acknowledged.
    changed = %{policy | revision: 1, effective: %{policy.effective | record_audio: false}}
    assert :ok = Enforcer.apply(ingress, changed, 500)
    assert {:error, :queue_full} = Ingress.push(ingress, audio_frame(2, <<2>>))
    TestSpeechToTextTransport.allow_audio(transport)
    assert_receive {:vxpipe_media_ingress, ^ingress, {:delivered, 1}}
    assert :ok = Enforcer.apply(capability, changed, 500)
    assert {:ok, ^resource, :ready} = Ingress.readiness(ingress)
    refute_receive {:test_stt_transport_started, _replacement, _connection}

    required = snapshot(2, ["part-human", "part-recipient"], :unrestricted, true)
    assert :ok = Enforcer.apply(ingress, required, 500)
    assert {:ok, changed_resource, :preparing} = Ingress.readiness(ingress)
    assert changed_resource.policy_interval == 2
    assert changed_resource.generation == resource.generation
  end

  test "closes selected activity ingress before a transcript-origin allocation rotates" do
    {capability, transport} = start_capability([], "part-agent")
    ingress = start_ingress(capability, activity_agent_id: "part-agent")
    first_policy = snapshot(0, ["part-human", "part-agent"], :unrestricted, true)
    next_policy = snapshot(1, ["part-human", "part-agent"], %{}, true)

    assert :ok = Enforcer.apply(capability, first_policy, 500)
    assert :ok = Enforcer.apply(ingress, first_policy, 500)
    assert :ok = Ingress.enable_source_cutover(ingress)
    connect_transport(capability, transport)
    assert {:ok, %{audio_origin: origin}} = SpeechToText.input_binding(capability)
    generation = origin.allocation_generation
    assert :ok = Ingress.bind_audio_origin(ingress, origin)

    assert :ok =
             Ingress.bind_native_generation(
               ingress,
               generation,
               Snapshot.interval(first_policy, :speech_to_text, "part-human")
             )

    assert :ok = Ingress.prepare_track(ingress, @track)
    assert :ok = Ingress.open(ingress)

    assert :ok = Ingress.push(ingress, audio_frame(1, <<1>>))
    assert_receive {:test_stt_audio, ^transport, <<1>>}
    assert_receive {:vxpipe_media_ingress, ^ingress, {:delivered, 1}}

    assert Snapshot.interval(first_policy, :speech_to_text, "part-human") !=
             Snapshot.interval(next_policy, :speech_to_text, "part-human")

    # The recognizer can receive the new policy before its ingress does.
    next_generation = make_ref()

    assert {:error, :stale_policy} =
             Ingress.bind_native_generation(
               ingress,
               next_generation,
               Snapshot.interval(next_policy, :speech_to_text, "part-human")
             )

    assert :ok = Enforcer.apply(ingress, next_policy, 500)
    assert :closed == :sys.get_state(ingress).opening_input_admission
    assert nil == :sys.get_state(ingress).audio_origin
    assert {:ok, _resource, :preparing} = Ingress.readiness(ingress)

    assert_receive {:vxpipe_stt_source_origin_invalidated, ^ingress,
                    %{participant_id: "part-human"}, ^origin, 1, ^generation}

    assert :ok = Enforcer.apply(capability, next_policy, 500)

    assert_receive {:test_stt_transport_started, replacement, _connection}
    refute replacement == transport
    assert :ok = Ingress.push(ingress, audio_frame(2, <<2>>))
    refute_receive {:test_stt_audio, ^replacement, <<2>>}

    connect_transport(capability, replacement)
    assert {:ok, %{audio_origin: next_origin}} = SpeechToText.input_binding(capability)
    assert next_origin.allocation_generation != origin.allocation_generation
    assert :ok = Ingress.bind_audio_origin(ingress, next_origin)
    active_source_epoch = make_ref()
    assert {:error, :source_epoch_required} = Ingress.open(ingress)
    assert :ok = Ingress.open(ingress, active_source_epoch)

    assert {:error, :stale_source_epoch} =
             Ingress.push(ingress, audio_frame(3, <<3>>, source_epoch: make_ref()))

    assert :ok =
             Ingress.push(ingress, audio_frame(4, <<4>>, source_epoch: active_source_epoch))

    assert_receive {:test_stt_audio, ^replacement, <<4>>}
  end

  test "keeps activity-only microphone demand and removes it on audio-route revocation" do
    ingress = start_ingress(self(), activity_agent_id: "part-agent")
    active = snapshot(0, ["part-human", "part-agent"], %{}, false)
    first_generation = make_ref()

    first_origin = %{
      allocation_generation: first_generation,
      audio_input_interval: 0,
      audio_output_interval: 0,
      agent_id: "part-agent"
    }

    assert :ok = Enforcer.apply(ingress, active, 500)
    assert :ok = Ingress.bind_audio_origin(ingress, first_origin)
    assert :ok = Ingress.push(ingress, audio_frame(1, <<1>>))

    assert_receive {:vxpipe_stt_audio, ^ingress, _, _,
                    %{allocation_generation: ^first_generation, input: 0, output: 0}}

    denied = %{active | revision: 1, effective: %{active.effective | audio_routes: %{}}}
    assert :ok = Enforcer.apply(ingress, denied, 500)
    assert :ok = Ingress.push(ingress, audio_frame(2, <<2>>))
    refute_receive {:vxpipe_stt_audio, ^ingress, _, _, _}

    restored = %{active | revision: 2}
    assert :ok = Enforcer.apply(ingress, restored, 500)
    next_generation = make_ref()
    policy = :sys.get_state(ingress).policy
    next_input = Snapshot.interval(policy, :audio_input, "part-human")
    next_output = Snapshot.interval(policy, :audio_output, "part-human")

    assert :ok =
             Ingress.bind_audio_origin(ingress, %{
               first_origin
               | allocation_generation: next_generation,
                 audio_input_interval: next_input,
                 audio_output_interval: next_output
             })

    assert :ok = Ingress.push(ingress, audio_frame(3, <<3>>))

    assert_receive {:vxpipe_stt_audio, ^ingress, _, _,
                    %{
                      allocation_generation: ^next_generation,
                      input: ^next_input,
                      output: ^next_output
                    }}
  end

  test "selected activity ingress remains closed without a bound native origin" do
    ingress = start_ingress(self(), activity_agent_id: "part-agent")
    active = snapshot(0, ["part-human", "part-agent"], %{}, false)
    assert :ok = Enforcer.apply(ingress, active, 500)

    assert :ok = Ingress.push(ingress, audio_frame(1, <<1>>))
    refute_receive {:vxpipe_stt_audio, ^ingress, _, _, _}
  end

  test "selected ingress readiness waits for its bound current audio origin" do
    {capability, transport} = start_capability([], "part-agent")
    ingress = start_ingress(capability, activity_agent_id: "part-agent")
    active = snapshot(0, ["part-human", "part-agent"], %{}, false)

    assert :ok = Enforcer.apply(capability, active, 500)
    assert :ok = Enforcer.apply(ingress, active, 500)
    connect_transport(capability, transport)
    assert :ok = Ingress.prepare_track(ingress, @track)

    assert {:ok, _resource, :preparing} = Ingress.readiness(ingress)

    assert {:ok, %{activity_origin: origin}} = SpeechToText.input_binding(capability)
    assert is_reference(origin.allocation_generation)
    assert :ok = Ingress.bind_audio_origin(ingress, origin)
    assert {:ok, _resource, :ready} = Ingress.readiness(ingress)
  end

  test "selected ingress readiness detects stale native generation with unchanged intervals" do
    {capability, transport} = start_capability([], "part-agent")
    ingress = start_ingress(capability, activity_agent_id: "part-agent")
    active = snapshot(0, ["part-human", "part-agent"], %{}, false)

    assert :ok = Enforcer.apply(capability, active, 500)
    assert :ok = Enforcer.apply(ingress, active, 500)
    connect_transport(capability, transport)
    assert :ok = Ingress.prepare_track(ingress, @track)
    assert {:ok, %{activity_origin: first}} = SpeechToText.input_binding(capability)
    assert :ok = Ingress.bind_audio_origin(ingress, first)
    assert {:ok, _resource, :ready} = Ingress.readiness(ingress)

    stale = %{first | allocation_generation: make_ref()}
    assert :ok = Ingress.bind_audio_origin(ingress, stale)
    assert {:ok, _resource, :preparing} = Ingress.readiness(ingress)
  end

  test "selected ingress stays preparing until a same-interval replacement is rebound" do
    {capability, transport} = start_capability([], "part-agent")
    ingress = start_ingress(capability, activity_agent_id: "part-agent")
    active = snapshot(0, ["part-human", "part-agent"], %{}, true)

    assert :ok = Enforcer.apply(capability, active, 500)
    assert :ok = Enforcer.apply(ingress, active, 500)
    connect_transport(capability, transport)
    assert :ok = Ingress.prepare_track(ingress, @track)
    assert {:ok, %{audio_origin: first}} = SpeechToText.input_binding(capability)
    assert :ok = Ingress.bind_audio_origin(ingress, first)
    assert {:ok, _resource, :ready} = Ingress.readiness(ingress)

    changed = %{active | revision: 1, present_participant_ids: MapSet.new(["part-human"])}
    assert :ok = Enforcer.apply(capability, changed, 500)
    assert :ok = Enforcer.apply(ingress, changed, 500)
    assert_receive {:test_stt_transport_started, replacement, _connection}
    connect_transport(capability, replacement)

    assert {:ok, %{activity_origin: nil, audio_origin: second}} =
             SpeechToText.input_binding(capability)

    assert first.allocation_generation != second.allocation_generation
    assert first.audio_input_interval == second.audio_input_interval
    assert first.audio_output_interval == second.audio_output_interval
    assert {:ok, _resource, :preparing} = Ingress.readiness(ingress)

    assert :ok = Ingress.bind_audio_origin(ingress, second)
    assert {:ok, _resource, :ready} = Ingress.readiness(ingress)
  end

  test "selected ingress keeps transcription audio after reverse route denial" do
    {capability, transport} = start_capability([], "part-agent")
    ingress = start_ingress(capability, activity_agent_id: "part-agent")
    active = snapshot(0, ["part-human", "part-agent"], %{}, true)

    assert :ok = Enforcer.apply(capability, active, 500)
    assert :ok = Enforcer.apply(ingress, active, 500)
    connect_transport(capability, transport)
    assert :ok = Ingress.prepare_track(ingress, @track)
    assert {:ok, %{activity_origin: first}} = SpeechToText.input_binding(capability)
    assert :ok = Ingress.bind_audio_origin(ingress, first)

    caller_only = %{
      active
      | revision: 1,
        effective: %{
          active.effective
          | audio_routes: %{"part-human" => MapSet.new(["part-agent"])}
        }
    }

    assert :ok = Enforcer.apply(capability, caller_only, 500)
    assert :ok = Enforcer.apply(ingress, caller_only, 500)
    assert_receive {:test_stt_transport_started, replacement, _connection}
    connect_transport(capability, replacement)

    assert {:ok, %{activity_origin: nil, audio_origin: audio_origin}} =
             SpeechToText.input_binding(capability)

    assert is_reference(audio_origin.allocation_generation)
    assert :ok = Ingress.bind_audio_origin(ingress, audio_origin)
    assert {:ok, _resource, :ready} = Ingress.readiness(ingress)
    assert :ok = Ingress.push(ingress, audio_frame(22, <<22>>))
    assert_receive {:test_stt_audio, ^replacement, <<22>>}
    assert_receive {:vxpipe_media_ingress, ^ingress, {:delivered, 22}}
  end

  test "selected ingress rejects a frame received before its close and reopen cutover" do
    clock = :atomics.new(1, [])
    :ok = :atomics.put(clock, 1, 1_000)

    ingress =
      start_ingress(self(),
        activity_agent_id: "part-agent",
        maximum_frames: 1,
        clock: fn -> :atomics.get(clock, 1) end
      )

    active = snapshot(0, ["part-human", "part-agent"], %{}, false)

    first = %{
      allocation_generation: make_ref(),
      audio_input_interval: 0,
      audio_output_interval: 0,
      agent_id: "part-agent"
    }

    assert :ok = Enforcer.apply(ingress, active, 500)
    assert :ok = Ingress.bind_audio_origin(ingress, first)
    :ok = :atomics.put(clock, 1, 1_001)
    assert :ok = Ingress.push(ingress, audio_frame(1, <<1>>, received_at: 1_001))
    assert_receive {:vxpipe_stt_audio, ^ingress, old_reference, _, _}

    assert :ok = Ingress.close(ingress)
    assert :ok = Ingress.push(ingress, audio_frame(2, <<2>>, received_at: 1_000))
    refute_receive {:vxpipe_stt_audio, ^ingress, _, _, _}

    :ok = :atomics.put(clock, 1, 1_002)
    second = %{first | allocation_generation: make_ref()}
    assert :ok = Ingress.bind_audio_origin(ingress, second)
    assert :ok = Ingress.open(ingress)

    assert {:error, :stale_frame} =
             Ingress.push(ingress, audio_frame(3, <<3>>, received_at: 1_000))

    :ok = :atomics.put(clock, 1, 1_003)
    assert :ok = Ingress.open(ingress)
    assert :ok = Ingress.push(ingress, audio_frame(4, <<4>>, received_at: 1_003))

    assert_receive {:vxpipe_stt_audio, ^ingress, current_reference, _,
                    %{allocation_generation: generation}}

    assert generation == second.allocation_generation

    send(ingress, {:vxpipe_stt_audio_result, self(), old_reference, 1, :ok})
    _ = :sys.get_state(ingress)
    refute_receive {:vxpipe_media_ingress, ^ingress, {:delivered, 1}}

    assert {:error, :queue_full} =
             Ingress.push(ingress, audio_frame(5, <<5>>, received_at: 1_003))

    send(ingress, {:vxpipe_stt_audio_result, self(), current_reference, 4, :ok})
    assert_receive {:vxpipe_media_ingress, ^ingress, {:delivered, 4}}
  end

  test "selected ingress cannot label pre-binding source audio with a fresh origin" do
    clock = :atomics.new(1, [])
    :ok = :atomics.put(clock, 1, 1_002)

    ingress =
      start_ingress(self(),
        activity_agent_id: "part-agent",
        clock: fn -> :atomics.get(clock, 1) end
      )

    active = snapshot(0, ["part-human", "part-agent"], %{}, false)

    origin = %{
      allocation_generation: make_ref(),
      audio_input_interval: 0,
      audio_output_interval: 0,
      agent_id: "part-agent"
    }

    assert :ok = Enforcer.apply(ingress, active, 500)
    assert :ok = Ingress.bind_audio_origin(ingress, origin)

    assert {:error, :stale_frame} =
             Ingress.push(ingress, audio_frame(1, <<1>>, received_at: 1_000))

    :ok = :atomics.put(clock, 1, 1_003)
    assert :ok = Ingress.push(ingress, audio_frame(2, <<2>>, received_at: 1_003))

    assert_receive {:vxpipe_stt_audio, ^ingress, _, _, %{allocation_generation: generation}}

    assert generation == origin.allocation_generation
  end

  test "the wait masks Opus and activity PCM without filling the next turn's queue" do
    ingress = start_ingress(self(), maximum_frames: 2, maximum_bytes: 7)
    decoded = %{payload: <<11, 12, 13, 14>>, sample_rate: 48_000, channels: 1, timestamp: 960}

    send(ingress, {:vxpipe_wait_input, :lookup, :begin})

    for i <- 1..8 do
      assert :ok = Ingress.push(ingress, audio_frame(i, <<8>>, activity_pcm: decoded))
    end

    assert_receive {:vxpipe_stt_audio, ^ingress, timing, packet, _}
    assert packet.sequence_number == 1
    assert packet.payload == <<0xF8, 0xFF, 0xFE>>
    assert packet.activity_pcm == %{decoded | payload: <<0, 0, 0, 0>>}
    send(ingress, {:vxpipe_wait_input, :lookup, :end})
    assert :ok = Ingress.push(ingress, audio_frame(9, <<17>>, received_at: 1_001))
    send(ingress, {:vxpipe_stt_audio_result, self(), timing, 1, :ok})
    assert_receive {:vxpipe_stt_audio, ^ingress, _, resumed, _}
    assert resumed.payload == <<17>>
  end

  test "an endpoint barrier seals the timing gap already queued for the recognizer" do
    ingress = start_ingress(self())
    :ok = Ingress.push(ingress, audio_frame(1, <<7>>))
    assert_receive {:vxpipe_stt_audio, ^ingress, before, _, _}
    send(ingress, {:vxpipe_wait_input, :lookup, :begin})
    :ok = Ingress.push(ingress, audio_frame(2, <<8>>))
    token = make_ref()
    send(ingress, {:stt_endpoint_barrier, self(), token})
    for i <- 3..4, do: assert(:ok = Ingress.push(ingress, audio_frame(i, <<8>>)))
    send(ingress, {:vxpipe_stt_audio_result, self(), before, 1, :ok})
    assert_receive {:vxpipe_stt_audio, ^ingress, timing, packet, _}
    assert packet.payload == <<0xF8, 0xFF, 0xFE>>
    send(ingress, {:vxpipe_stt_audio_result, self(), timing, 2, :ok})
    assert_receive {:stt_endpoint_drained, ^token}
    assert_receive {:vxpipe_stt_audio, ^ingress, _, after_barrier, _}
    assert after_barrier.payload == <<0xFB, 2, 0xFF, 0xFE, 0xFF, 0xFE>>
  end

  test "timing acknowledgements do not report caller delivery or clear caller overflow" do
    ingress = start_ingress(self(), maximum_frames: 1)
    send(ingress, {:vxpipe_wait_input, :lookup, :begin})
    :ok = Ingress.push(ingress, audio_frame(1, <<8>>))
    assert_receive {:vxpipe_stt_audio, ^ingress, first, _, _}
    :ok = Ingress.push(ingress, audio_frame(2, <<8>>))
    send(ingress, {:vxpipe_wait_input, :lookup, :end})
    :ok = Ingress.push(ingress, audio_frame(3, <<9>>, received_at: 1_001))

    assert {:error, :queue_full} =
             Ingress.push(ingress, audio_frame(4, <<9>>, received_at: 1_001))

    send(ingress, {:vxpipe_stt_audio_result, self(), first, 1, :ok})
    assert_receive {:vxpipe_stt_audio, ^ingress, second, _, _}
    send(ingress, {:vxpipe_stt_audio_result, self(), second, 2, {:error, :policy_denied}})
    assert_receive {:vxpipe_stt_audio, ^ingress, caller, %{sequence_number: 3}, _}
    assert :sys.get_state(ingress).consecutive_overflows == 1
    refute_received {:vxpipe_media_ingress, ^ingress, _}
    send(ingress, {:vxpipe_stt_audio_result, self(), caller, 3, :ok})
    assert_receive {:vxpipe_media_ingress, ^ingress, {:delivered, 3}}
  end

  test "one held gap behind unfinished audio cannot take either caller slot" do
    ingress = start_ingress(self(), maximum_frames: 2, maximum_bytes: 6)
    :ok = Ingress.push(ingress, audio_frame(1, <<1, 2, 3>>))
    assert_receive {:vxpipe_stt_audio, ^ingress, before, _, _}
    send(ingress, {:vxpipe_wait_input, :lookup, :begin})
    for i <- 2..6, do: assert(:ok = Ingress.push(ingress, audio_frame(i, <<8>>)))
    send(ingress, {:vxpipe_wait_input, :lookup, :end})
    :ok = Ingress.push(ingress, audio_frame(7, <<4, 5, 6>>, received_at: 1_001))
    send(ingress, {:vxpipe_stt_audio_result, self(), before, 1, :ok})
    assert_receive {:vxpipe_stt_audio, ^ingress, timing, packet, _}
    assert packet.payload == <<0xFB, 2, 0xFF, 0xFE, 0xFF, 0xFE>>
    send(ingress, {:vxpipe_stt_audio_result, self(), timing, packet.sequence_number, :ok})
    assert_receive {:vxpipe_stt_audio, ^ingress, _, resumed, _}
    assert resumed.payload == <<4, 5, 6>>
  end

  for {budget, count} <- [{32_000, 5}, {2_000, 1}] do
    test "discontinuous Opus transmission still endpoints with a #{budget} byte budget" do
      ingress = start_ingress(self(), maximum_bytes: unquote(budget))

      activity = %{
        payload: :binary.copy(<<42, 43>>, 960),
        sample_rate: 48_000,
        channels: 1,
        timestamp: 960
      }

      :ok = Ingress.push(ingress, audio_frame(1, <<0xF8, 1, 2>>, activity_pcm: activity))
      assert_receive {:vxpipe_stt_audio, ^ingress, before, _, _}
      send(ingress, {:vxpipe_stt_audio_result, self(), before, 1, :ok})
      send(ingress, {:vxpipe_wait_input, :lookup, :begin})
      # The source sends nothing during the hold.
      assert_receive {:vxpipe_stt_audio, ^ingress, gap, timing, _}, 1_000
      count = unquote(count)

      expected =
        if count == 1,
          do: <<0xF8, 0xFF, 0xFE>>,
          else: <<0xFB, 5>> <> :binary.copy(<<0xFF, 0xFE>>, 5)

      assert timing.payload == expected
      assert timing.activity_pcm.payload == :binary.copy(<<0, 0>>, 960 * count)
      assert timing.activity_pcm.timestamp == timing.timestamp
      send(ingress, {:vxpipe_wait_input, :lookup, :end})
      send(ingress, {:vxpipe_stt_audio_result, self(), gap, timing.sequence_number, :ok})
      :ok = Ingress.push(ingress, audio_frame(2, <<0xF8, 4>>, received_at: 1_001))
      assert_receive {:vxpipe_stt_audio, ^ingress, ref, %{payload: <<0xF8, 4>>}, _}
      send(ingress, {:vxpipe_stt_audio_result, self(), ref, 2, :ok})
      assert_receive {:vxpipe_media_ingress, ^ingress, {:delivered, 2}}
      refute_receive {:vxpipe_stt_audio, ^ingress, _, _, _}, 180
    end
  end

  test "a retired wait clock cannot inject silence after a fresh caller frame" do
    ingress = start_ingress(self(), maximum_bytes: 32_000)
    :ok = Ingress.push(ingress, audio_frame(1, <<0xF8, 1, 2>>))
    assert_receive {:vxpipe_stt_audio, ^ingress, before, _, _}
    send(ingress, {:vxpipe_stt_audio_result, self(), before, 1, :ok})
    send(ingress, {:vxpipe_wait_input, :lookup, :begin})
    suppressed = make_ref()
    send(ingress, {:vxpipe_wait_turn, suppressed, :started})
    send(ingress, {:vxpipe_wait_turn, make_ref(), :ended})
    send(ingress, {:vxpipe_wait_input, :lookup, :end})
    timer = :sys.get_state(ingress).gap.endpoint.timer
    :ok = Ingress.push(ingress, audio_frame(2, <<0xF8, 4>>, received_at: 1_001))
    assert_receive {:vxpipe_stt_audio, ^ingress, ref, %{payload: <<0xF8, 4>>}, _}
    send(ingress, {:timeout, timer, :wait_endpoint})
    send(ingress, {:vxpipe_stt_audio_result, self(), ref, 2, :ok})
    assert_receive {:vxpipe_media_ingress, ^ingress, {:delivered, 2}}
    assert :sys.get_state(ingress).gap.endpoint == nil
    refute_received {:vxpipe_stt_audio, ^ingress, _, _, _}
  end

  test "a second suppressed onset and an immediate new wait retain the same bounded clock" do
    ingress = start_ingress(self(), maximum_bytes: 32_000)
    :ok = Ingress.push(ingress, audio_frame(1, <<0xF8, 1, 2>>))
    assert_receive {:vxpipe_stt_audio, ^ingress, before, _, _}
    send(ingress, {:vxpipe_stt_audio_result, self(), before, 1, :ok})
    send(ingress, {:vxpipe_wait_input, :first, :begin})
    first = make_ref()
    second = make_ref()
    send(ingress, {:vxpipe_wait_turn, first, :started})
    send(ingress, {:vxpipe_wait_turn, first, :ended})
    send(ingress, {:vxpipe_wait_turn, second, :started})
    send(ingress, {:vxpipe_wait_input, :first, :end})
    assert %{turn: ^second} = :sys.get_state(ingress).gap.endpoint
    send(ingress, {:vxpipe_wait_input, :second, :begin})
    send(ingress, {:vxpipe_wait_input, :second, :end})
    assert %{turn: ^second} = :sys.get_state(ingress).gap.endpoint
    assert_receive {:vxpipe_stt_audio, ^ingress, _, packet, _}, 1_000
    assert packet.payload == <<0xFB, 5>> <> :binary.copy(<<0xFF, 0xFE>>, 5)
    send(ingress, {:vxpipe_wait_turn, second, :ended})
    assert :sys.get_state(ingress).gap.endpoint == nil
  end

  test "a small gap reserves credit only for samples it actually retained" do
    ingress = start_ingress(self(), maximum_bytes: 2_000)

    decoded = %{
      payload: :binary.copy(<<42, 43>>, 960),
      sample_rate: 48_000,
      channels: 1,
      timestamp: 960
    }

    :ok = Ingress.push(ingress, audio_frame(1, <<0xF8, 1, 2>>, activity_pcm: decoded))
    assert_receive {:vxpipe_stt_audio, ^ingress, _, _, _}
    send(ingress, {:vxpipe_wait_input, :lookup, :begin})

    for seq <- 2..6 do
      :ok = Ingress.push(ingress, audio_frame(seq, <<0xF8, 2, 1>>, activity_pcm: decoded))
    end

    assert :sys.get_state(ingress).gap.endpoint.supplied_us == 20_000
  end

  test "unsupported decoded clocks are never used as a silence template" do
    alias Vxpipe.CallEngine.Media.Ingress.EndpointSilence
    pcm = %{payload: <<1, 2>>, timestamp: 960, sample_rate: 8_000, channels: 2}
    assert EndpointSilence.observe(audio_frame(1, <<0xF8, 1>>, activity_pcm: pcm)) == nil
  end

  test "a long held gap behind unfinished audio coalesces into bounded Opus silence" do
    ingress = start_ingress(self(), maximum_frames: 2, maximum_bytes: 2_000)
    :ok = Ingress.push(ingress, audio_frame(1, <<7>>))
    assert_receive {:vxpipe_stt_audio, ^ingress, before, _, _}
    send(ingress, {:vxpipe_wait_input, :lookup, :begin})
    for i <- 2..121, do: assert(:ok = Ingress.push(ingress, audio_frame(i, <<8>>)))
    send(ingress, {:vxpipe_wait_input, :lookup, :end})
    :ok = Ingress.push(ingress, audio_frame(122, <<17>>, received_at: 1_001))
    send(ingress, {:vxpipe_stt_audio_result, self(), before, 1, :ok})

    for _ <- 1..8 do
      assert_receive {:vxpipe_stt_audio, ^ingress, timing, packet, _}
      assert packet.payload == <<0xFB, 6>> <> :binary.copy(<<0xFF, 0xFE>>, 6)
      send(ingress, {:vxpipe_stt_audio_result, self(), timing, packet.sequence_number, :ok})
    end

    assert_receive {:vxpipe_stt_audio, ^ingress, _, resumed, _}
    assert resumed.payload == <<17>>
  end

  test "silence preserves packet duration for short, long and multi-frame Opus input" do
    ingress = start_ingress(self())
    send(ingress, {:vxpipe_wait_input, :lookup, :begin})
    silence = <<255, 254>>

    for {input, muted} <- [
          {<<0xE0, 1>>, <<0xE0>> <> silence},
          {<<0xE8, 2>>, <<0xE8>> <> silence},
          {<<0x60, 3>>, <<0xF0>> <> silence},
          {<<0x10, 4>>, <<0xFB, 2>> <> :binary.copy(silence, 2)},
          {<<0x18, 5>>, <<0xFB, 3>> <> :binary.copy(silence, 3)},
          {<<0xF9, 6, 6>>, <<0xFB, 2>> <> :binary.copy(silence, 2)},
          {<<0xFA, 1, 7, 7>>, <<0xFB, 2>> <> :binary.copy(silence, 2)},
          {<<0xFB, 6, 1, 1, 1, 1, 1, 1>>, <<0xFB, 6>> <> :binary.copy(silence, 6)}
        ] do
      assert :ok = Ingress.push(ingress, audio_frame(1, input))
      assert_receive {:vxpipe_stt_audio, ^ingress, ref, packet, _}
      assert packet.payload == muted
      send(ingress, {:vxpipe_stt_audio_result, self(), ref, 1, :ok})
    end
  end

  test "a held linear16 recognizer receives silence of the same size" do
    ingress = start_ingress(self())
    send(ingress, {:vxpipe_wait_input, :lookup, :begin})
    assert :ok = Ingress.push(ingress, audio_frame(1, <<42, 43, 44, 45>>, codec: :linear16))
    assert_receive {:vxpipe_stt_audio, ^ingress, _, packet, _}
    assert packet.payload == <<0, 0, 0, 0>>
  end

  test "decoded activity PCM shares the existing ingress byte credit" do
    {capability, transport} = start_capability()
    ingress = start_ingress(capability, maximum_bytes: 6)
    connect_transport(capability, transport)
    assert :ok = Ingress.prepare_track(ingress, @track)
    decoded = %{payload: :binary.copy(<<0>>, 8), sample_rate: 48_000, channels: 1, timestamp: 960}

    assert {:error, :queue_full} =
             Ingress.push(
               ingress,
               audio_frame(1, <<1, 2>>, activity_pcm: decoded)
             )

    valid = %{decoded | payload: <<0, 0>>}
    assert :ok = Ingress.push(ingress, audio_frame(2, <<1, 2>>, activity_pcm: valid))
    assert_receive {:test_stt_audio, ^transport, <<1, 2>>}
    assert_receive {:vxpipe_media_ingress, ^ingress, {:delivered, 2}}
    assert :ok = Ingress.push(ingress, audio_frame(3, <<3, 4>>, activity_pcm: valid))
    assert_receive {:vxpipe_media_ingress, ^ingress, {:delivered, 3}}
  end

  test "bounds queued audio while preserving accepted frame order" do
    {capability, transport} = start_capability(send_mode: :manual)

    ingress =
      start_supervised!(
        {Ingress,
         @identity ++
           [
             capability: capability,
             owner: self(),
             maximum_frames: 2,
             maximum_bytes: 6,
             maximum_age_ms: 1_000,
             maximum_consecutive_overflows: 3,
             clock: fn -> 1_000 end
           ]}
      )

    connect_transport(capability, transport)
    assert :ok = Ingress.push(ingress, audio_frame(1, <<1, 1, 1>>))
    assert_receive {:test_stt_audio, ^transport, <<1, 1, 1>>}

    assert :ok = Ingress.push(ingress, audio_frame(2, <<2, 2, 2>>))
    assert {:error, :queue_full} = Ingress.push(ingress, audio_frame(3, <<3>>))

    TestSpeechToTextTransport.allow_audio(transport)
    assert_receive {:test_stt_audio, ^transport, <<2, 2, 2>>}

    TestSpeechToTextTransport.allow_audio(transport)
    assert_receive {:vxpipe_media_ingress, ^ingress, {:delivered, 2}}
  end

  test "rejects stale and wrongly scoped frames before provider delivery" do
    {capability, transport} = start_capability()

    ingress =
      start_supervised!(
        {Ingress,
         @identity ++
           [
             capability: capability,
             owner: self(),
             maximum_frames: 2,
             maximum_bytes: 32,
             maximum_age_ms: 100,
             maximum_consecutive_overflows: 2,
             clock: fn -> 1_000 end
           ]}
      )

    assert {:error, :stale_frame} =
             Ingress.push(ingress, audio_frame(1, <<1>>, received_at: 899))

    assert {:error, :wrong_connection} =
             Ingress.push(ingress, audio_frame(2, <<2>>, connection_id: "conn-other"))

    refute_receive {:test_stt_audio, ^transport, _audio}
  end

  test "binds the stream to the first accepted audio track" do
    {capability, transport} = start_capability(send_mode: :manual)

    ingress =
      start_supervised!(
        {Ingress,
         @identity ++
           [
             capability: capability,
             maximum_frames: 2,
             maximum_bytes: 32,
             maximum_age_ms: 1_000,
             maximum_consecutive_overflows: 2,
             clock: fn -> 1_000 end
           ]}
      )

    connect_transport(capability, transport)
    assert :ok = Ingress.push(ingress, audio_frame(1, <<1>>))
    assert_receive {:test_stt_audio, ^transport, <<1>>}

    assert {:error, :wrong_track} =
             Ingress.push(ingress, audio_frame(2, <<2>>, track_id: "track-other"))
  end

  test "drops a queued frame that ages out before delivery" do
    clock = start_supervised!({Agent, fn -> 1_000 end})
    {capability, transport} = start_capability(send_mode: :manual)

    ingress =
      start_supervised!(
        {Ingress,
         @identity ++
           [
             capability: capability,
             owner: self(),
             maximum_frames: 2,
             maximum_bytes: 6,
             maximum_age_ms: 100,
             maximum_consecutive_overflows: 3,
             clock: fn -> Agent.get(clock, & &1) end
           ]}
      )

    connect_transport(capability, transport)
    assert :ok = Ingress.push(ingress, audio_frame(1, <<1, 1, 1>>))
    assert_receive {:test_stt_audio, ^transport, <<1, 1, 1>>}
    assert :ok = Ingress.push(ingress, audio_frame(2, <<2, 2, 2>>))

    Agent.update(clock, fn _now -> 1_101 end)
    TestSpeechToTextTransport.allow_audio(transport)

    assert_receive {:vxpipe_media_ingress, ^ingress, {:dropped, :stale, 2}}
    refute_receive {:test_stt_audio, ^transport, <<2, 2, 2>>}
  end

  test "fails the STT stream after sustained overflow" do
    {capability, transport} = start_capability(send_mode: :manual)
    capability_monitor = Process.monitor(capability)

    ingress =
      start_supervised!(
        {Ingress,
         @identity ++
           [
             capability: capability,
             owner: self(),
             maximum_frames: 1,
             maximum_bytes: 3,
             maximum_age_ms: 1_000,
             maximum_consecutive_overflows: 2,
             clock: fn -> 1_000 end
           ]}
      )

    ingress_monitor = Process.monitor(ingress)

    connect_transport(capability, transport)
    assert :ok = Ingress.push(ingress, audio_frame(1, <<1, 1, 1>>))
    assert_receive {:test_stt_audio, ^transport, <<1, 1, 1>>}
    assert {:error, :queue_full} = Ingress.push(ingress, audio_frame(2, <<2>>))
    assert {:error, :media_overloaded} = Ingress.push(ingress, audio_frame(3, <<3>>))

    assert_receive {:DOWN, ^ingress_monitor, :process, ^ingress, :media_overloaded}

    TestSpeechToTextTransport.allow_audio(transport)
    assert_receive {:vxpipe_stt_unavailable, ^capability, _, :media_overloaded}
    assert_receive {:DOWN, ^capability_monitor, :process, ^capability, :media_overloaded}
  end

  test "purges queued audio and gates later input at each media-policy revision" do
    {capability, transport} = start_capability(send_mode: :manual)

    ingress =
      start_supervised!(
        {Ingress,
         @identity ++
           [
             capability: capability,
             maximum_frames: 3,
             maximum_bytes: 32,
             maximum_age_ms: 1_000,
             maximum_consecutive_overflows: 2,
             owner: self(),
             clock: fn -> 1_000 end
           ]}
      )

    connect_transport(capability, transport)
    assert :ok = Ingress.push(ingress, audio_frame(1, <<1>>))
    assert_receive {:test_stt_audio, ^transport, <<1>>}
    assert :ok = Ingress.push(ingress, audio_frame(2, <<2>>))

    assert :ok = Enforcer.apply(ingress, snapshot(0, ["part-human"], %{}, false), 500)
    TestSpeechToTextTransport.allow_audio(transport)
    _ = :sys.get_state(ingress)
    refute_receive {:test_stt_audio, ^transport, <<2>>}

    assert :ok = Ingress.push(ingress, audio_frame(3, <<3>>))
    refute_receive {:test_stt_audio, ^transport, <<3>>}

    routes = %{"part-human" => MapSet.new(["part-recipient"])}

    assert :ok =
             Enforcer.apply(
               ingress,
               snapshot(1, ["part-human", "part-recipient"], routes, false),
               500
             )

    assert :ok = Ingress.push(ingress, audio_frame(4, <<4>>))
    assert_receive {:test_stt_audio, ^transport, <<4>>}
    TestSpeechToTextTransport.allow_audio(transport)
    assert_receive {:vxpipe_media_ingress, ^ingress, {:delivered, 4}}
  end

  test "forwards live microphone audio to the STS target without affecting STT delivery" do
    {capability, transport} = start_capability()
    ingress = start_ingress(capability, sts_target: self())
    connect_transport(capability, transport)
    assert :ok = Ingress.prepare_track(ingress, @track)
    assert :ok = Ingress.push(ingress, audio_frame(1, <<7, 7>>))
    assert_receive {:test_stt_audio, ^transport, <<7, 7>>}
    assert_receive {:vxpipe_ingress_sts_audio, "part-human", <<7, 7>>}
  end

  test "a dead STS target never blocks STT delivery" do
    {capability, transport} = start_capability()
    dead = spawn(fn -> :ok end)
    ingress = start_ingress(capability, sts_target: dead)
    connect_transport(capability, transport)
    assert :ok = Ingress.prepare_track(ingress, @track)
    assert :ok = Ingress.push(ingress, audio_frame(1, <<9>>))
    assert_receive {:test_stt_audio, ^transport, <<9>>}
    assert_receive {:vxpipe_media_ingress, ^ingress, {:delivered, 1}}
  end

  defp start_ingress(capability, options \\ []) do
    clock =
      if is_binary(Keyword.get(options, :activity_agent_id)),
        do: fn -> 999 end,
        else: fn -> 1_000 end

    start_supervised!(
      {Ingress,
       Keyword.merge(
         @identity ++
           [
             capability: capability,
             owner: self(),
             maximum_frames: 3,
             maximum_bytes: 32,
             maximum_age_ms: 1_000,
             maximum_consecutive_overflows: 3,
             clock: clock
           ],
         options
       )}
    )
  end

  defp connect_transport(capability, transport) do
    TestSpeechToTextTransport.deliver(
      transport,
      JSON.encode!(%{"type" => "Connected", "request_id" => "prepared-input", "sequence_id" => 0})
    )

    assert_receive {:vxpipe_stt_signal, ^capability, _identity, %{kind: :connected}}
  end

  defp start_capability(transport_options \\ [], activity_agent_id \\ nil) do
    assert {:ok, provider} =
             Flux.new(
               api_key: "runtime-secret",
               model: "flux-general-en",
               encoding: :opus,
               sample_rate: 48_000
             )

    tree = start_supervised!({CapabilityTree, owner: self()}, id: make_ref())

    provider_options = [
      model: provider.model,
      encoding: provider.encoding,
      sample_rate: provider.sample_rate
    ]

    capability =
      start_supervised!(
        {SpeechToText,
         @identity ++
           [
             owner: self(),
             activity_agent_id: activity_agent_id,
             speech_scope: CapabilityTree.scope(tree),
             provider: {FluxSession, provider_options},
             provider_private: [
               config: provider,
               wire_module: TestSpeechToTextTransport,
               wire_options: Keyword.put(transport_options, :observer, self())
             ]
           ]}
      )

    assert_receive {:test_stt_transport_started, transport, _connection}
    {capability, transport}
  end

  defp audio_frame(sequence, payload, overrides \\ []) do
    fields =
      @identity ++
        [
          track_id: "track-audio",
          codec: :opus,
          sample_rate: 48_000,
          channels: 1,
          sequence_number: sequence,
          timestamp: sequence * 960,
          payload: payload,
          received_at: 1_000
        ]

    struct!(AudioFrame, Keyword.merge(fields, overrides))
  end

  defp snapshot(revision, present, transcript_routes, save_transcripts) do
    %Snapshot{
      revision: revision,
      present_participant_ids: MapSet.new(present),
      effective: %Effective{
        audio_routes: :unrestricted,
        transcript_routes: transcript_routes,
        record_audio: true,
        save_transcripts: save_transcripts
      }
    }
  end
end
