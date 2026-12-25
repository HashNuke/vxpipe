defmodule Vxpipe.CallEngine.RoomRecordingPolicyPreparationTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.{
    FlowDefinition,
    CallInvocation,
    FlowDefinitionCompiler,
    RoomMixer,
    RoomRecording,
    TestRecordingWriter
  }

  alias Vxpipe.CallEngine.Media.EgressAcceptedFrame
  alias Vxpipe.CallEngine.Media.NormalizedFrame
  alias Vxpipe.CallEngine.MediaPolicy.{Authority, Enforcer, Snapshot}
  alias Vxpipe.CallEngine.Recording.EgressHandoff

  test "a later transfer can prepare a missing microphone after the writer recovers" do
    failure = :atomics.new(1, [])
    :ok = :atomics.put(failure, 1, 1)
    context = start_context(failure: failure, fail_mode: :returning)
    assert :ok = attach_caller(context, "returning")
    mode = {:individual_track, context.caller, "returning", "microphone"}
    push(context, context.caller, 1, 0, mode)
    assert_receive {:test_recording_writer_rejected, ^mode}
    assert {:ok, _, :preparing} = RoomRecording.readiness(context.recording)

    :ok = :atomics.put(failure, 1, 0)

    assert {:ok, prepared} =
             RoomRecording.prepare_policy(
               context.recording,
               context.candidate,
               [:room_track, mode | tracks(context)],
               context.options
             )

    assert_receive {:test_recording_writer_opened, _, _, %{mode: ^mode, stream_id: stream}}
    assert {:ok, _} = Authority.admit(context.authority, context.joining)
    assert {:ok, _, :ready} = RoomRecording.readiness(context.recording)
    assert Enum.any?(prepared.resources, &match?(%{binding: {^stream, _}}, &1))
    push(context, context.caller, 2, 2, mode)
    assert_receive {:test_recording_chunk, ^stream, %{sequence: 0}}
  end

  test "an unchanged recording grant survives candidate adoption until the first frame" do
    context = start_context()
    assert :ok = attach_caller(context, "silent")

    assert {:ok, _} =
             RoomRecording.prepare_policy(
               context.recording,
               context.candidate,
               [:room_track | tracks(context)],
               context.options
             )

    assert {:ok, adopted} = Authority.admit(context.authority, context.joining)
    assert adopted.revision > context.candidate.base_snapshot.revision

    assert Snapshot.interval(adopted, :recording) ==
             Snapshot.interval(context.candidate.base_snapshot, :recording)

    mode = {:individual_track, context.caller, "silent", "microphone"}
    push(context, context.caller, 1, 0, mode)
    assert_receive {:test_recording_writer_opened, _, _, %{mode: ^mode, reconnection: 1}}
    assert %{accepted_chunks: 1, rejected_chunks: 0} = RoomRecording.stats(context.recording)
  end

  test "a policy that restores recording prepares the replacement under a new interval" do
    context = start_context()
    assert :ok = attach_caller(context, "silent")
    participants = context.candidate.base_snapshot.present_participant_ids

    assert {:ok, denied} =
             Authority.preview_presence(
               context.authority,
               MapSet.put(participants, context.restricted)
             )

    assert {:ok, _} = RoomRecording.prepare_policy(context.recording, denied, [], context.options)
    assert {:ok, off} = Authority.admit(context.authority, context.restricted)
    refute off.effective.record_audio
    mode = {:individual_track, context.caller, "silent", "microphone"}
    push(context, context.caller, 1, 0, mode)
    assert %{accepted_chunks: 0} = RoomRecording.stats(context.recording)

    assert {:ok, restored} = Authority.preview_presence(context.authority, participants)

    assert {:ok, _} =
             RoomRecording.prepare_policy(
               context.recording,
               restored,
               [:room_track, mode],
               context.options
             )

    assert {:ok, on} = Authority.leave(context.authority, context.restricted)
    assert on.effective.record_audio
    assert Snapshot.interval(on, :recording) > Snapshot.interval(off, :recording)
    assert_receive {:test_recording_writer_opened, _, _, %{mode: ^mode, stream_id: stream}}
    push(context, context.caller, 2, 2, mode)
    assert_receive {:test_recording_chunk, ^stream, %{sequence: 0, offset_samples: 2}}
    assert %{accepted_chunks: 1, rejected_chunks: 0} = RoomRecording.stats(context.recording)
  end

  for timing <- [:before, :during] do
    @timing timing
    test "a live microphone joining #{timing} preparation avoids staged suffixes", _ do
      context = start_context()
      caller = context.caller

      live = {:individual_track, caller, "returning", "microphone"}
      future = {:individual_track, caller, "candidate", "microphone"}

      if @timing == :before, do: assert(:ok = attach_caller(context, "returning"))

      assert {:ok, prepared} =
               RoomRecording.prepare_policy(
                 context.recording,
                 context.candidate,
                 [:room_track, future | tracks(context)],
                 context.options
               )

      assert_receive {:test_recording_writer_opened, _, _, %{mode: ^future, reconnection: 1}}
      if @timing == :during, do: assert(:ok = attach_caller(context, "returning"))
      push(context, caller, 1, 0, live)

      assert_receive {:test_recording_writer_opened, _, _,
                      %{mode: ^live, reconnection: 2, stream_id: stream}}

      assert_receive {:test_recording_chunk, ^stream, %{sequence: 0}}

      assert :ok = RoomRecording.discard_policy(context.recording, prepared.token)
      push(context, caller, 2, 2, live)
      assert_receive {:test_recording_chunk, ^stream, %{sequence: 1}}
      assert %{rejected_chunks: 0} = RoomRecording.stats(context.recording)
    end
  end

  test "prepares future writers privately and preserves live sequence numbers through adoption" do
    context = start_context()
    assert {:ok, live, :ready} = RoomRecording.readiness(context.recording)

    assert {:ok, prepared} =
             RoomRecording.prepare_policy(
               context.recording,
               context.candidate,
               [:room_track | tracks(context)],
               context.options
             )

    joining_track = track(context.joining)
    assert_receive {:test_recording_writer_opened, source, source, %{mode: ^joining_track}}
    refute source == context.recording
    assert {:ok, ^live, :ready} = RoomRecording.readiness(context.recording)

    assert {:ok, ^prepared} =
             RoomRecording.prepare_policy(
               context.recording,
               context.candidate,
               [:room_track | tracks(context)],
               context.options
             )

    refute_receive {:test_recording_writer_opened, _caller, _source, _stream}

    offer_room(context, context.caller, "connection-egress-1", 0)
    push(context, context.caller, 1, 0)
    assert_receive {:test_recording_chunk, "room-track", %{sequence: 0, offset_samples: 0}}

    assert_receive {:test_recording_chunk, caller_stream,
                    %{sequence: 0, source_participant_ids: [caller]}}

    assert caller == context.caller
    assert {:ok, snapshot} = Authority.admit(context.authority, context.joining)
    assert snapshot == context.candidate.snapshot

    for resource <- prepared.resources do
      assert {:ok, ^resource, :ready} = resource.adapter.readiness_binding(resource)
    end

    assert {:error, :stale_preparation} =
             RoomRecording.discard_policy(context.recording, prepared.token)

    push(context, context.caller, 2, 2)
    assert_receive {:test_recording_chunk, ^caller_stream, %{sequence: 1}}
    push(context, context.joining, 1, 4)

    assert_receive {:test_recording_chunk, _joining_stream,
                    %{sequence: 0, source_participant_ids: [joining]}}

    assert joining == context.joining
    refute_receive {:test_recording_writer_opened, _caller, _source, _stream}
  end

  for restoration <- [:live_tracks, :new_candidate] do
    @tag restoration: restoration
    test "discard and phase loss close only pending writers and permit #{restoration}", %{
      restoration: restoration
    } do
      context = start_context()
      phase = start_supervised!({Agent, fn -> :phase end})
      options = Keyword.put(context.options, :owner, phase)
      assert {:ok, live, :ready} = RoomRecording.readiness(context.recording)

      assert {:ok, prepared} =
               RoomRecording.prepare_policy(
                 context.recording,
                 context.candidate,
                 tracks(context),
                 options
               )

      assert_receive {:test_recording_writer_opened, source, source, _stream}
      monitor = Process.monitor(source)
      assert :ok = RoomRecording.discard_policy(context.recording, prepared.token)
      assert_receive {:DOWN, ^monitor, :process, ^source, _reason}
      assert {:ok, ^live, :ready} = RoomRecording.readiness(context.recording)

      assert {:ok, retry} =
               RoomRecording.prepare_policy(
                 context.recording,
                 context.candidate,
                 tracks(context),
                 options
               )

      assert_receive {:test_recording_writer_opened, replacement, replacement, _stream}
      refute replacement == source
      monitor = Process.monitor(replacement)
      stop_supervised!(Agent)
      assert_receive {:DOWN, ^monitor, :process, ^replacement, _reason}, 1_000

      assert {:error, :policy_not_ready} =
               Enforcer.apply(context.recording, context.candidate.snapshot, 1_000)

      case restoration do
        :live_tracks ->
          assert :ok =
                   RoomRecording.prepare_tracks(
                     context.recording,
                     [track(context.caller)],
                     Snapshot.interval(context.candidate.base_snapshot, :recording)
                   )

          assert {:error, :policy_not_ready} =
                   Enforcer.apply(context.recording, context.candidate.snapshot, 1_000)

          assert :ok = RoomRecording.discard_policy(context.recording, retry.token)

        :new_candidate ->
          assert {:error, :preparation_conflict} =
                   RoomRecording.prepare_policy(
                     context.recording,
                     context.candidate,
                     tracks(context),
                     options
                   )

          assert {:ok, fresh} =
                   RoomRecording.prepare_policy(
                     context.recording,
                     context.candidate,
                     tracks(context),
                     context.options
                   )

          refute fresh.token == retry.token

          assert {:error, :stale_preparation} =
                   RoomRecording.discard_policy(context.recording, retry.token)

          assert :ok = RoomRecording.discard_policy(context.recording, fresh.token)
      end

      assert {:ok, ^live, :ready} = RoomRecording.readiness(context.recording)
      assert Authority.snapshot(context.authority) == context.candidate.base_snapshot
      offer_room(context, context.caller, "connection-egress-1", 0)
      push(context, context.caller, 1, 0)
      assert_receive {:test_recording_chunk, "room-track", %{sequence: 0}}
    end
  end

  test "a local writer must become ready before the future policy can be adopted" do
    readiness = :atomics.new(1, [])
    context = start_context(readiness: readiness)
    :ok = :atomics.put(readiness, 1, 2)

    assert {:ok, prepared} =
             RoomRecording.prepare_policy(
               context.recording,
               context.candidate,
               tracks(context),
               context.options
             )

    recorder = Enum.find(prepared.resources, &(&1.kind == :recording))
    assert {:ok, ^recorder, :preparing} = RoomRecording.readiness_binding(recorder)

    assert {:error, :policy_not_ready} =
             Enforcer.apply(context.recording, context.candidate.snapshot, 1_000)

    :ok = :atomics.put(readiness, 1, 0)
    assert {:ok, ^recorder, :ready} = RoomRecording.readiness_binding(recorder)
    assert {:ok, _snapshot} = Authority.admit(context.authority, context.joining)
    assert {:ok, ^recorder, :ready} = RoomRecording.readiness_binding(recorder)
  end

  test "recording denial discards private writers and excludes writers from readiness" do
    readiness = :atomics.new(1, [])
    context = start_context(readiness: readiness)
    :ok = :atomics.put(readiness, 1, 2)

    assert {:ok, prepared} =
             RoomRecording.prepare_policy(
               context.recording,
               context.candidate,
               tracks(context),
               context.options
             )

    joining_track = track(context.joining)

    assert_receive {:test_recording_writer_opened, private_writer, private_writer,
                    %{mode: ^joining_track}}

    monitor = Process.monitor(private_writer)

    assert {:ok, denied} =
             Authority.preview_presence(
               context.authority,
               MapSet.put(context.candidate.snapshot.present_participant_ids, context.restricted)
             )

    assert {:ok, without_recording} =
             RoomRecording.prepare_policy(context.recording, denied, [], context.options)

    assert without_recording.token == prepared.token
    assert_receive {:DOWN, ^monitor, :process, ^private_writer, _reason}, 1_000
    refute Enum.any?(without_recording.resources, &(&1.kind == :recording_writer))
    resource = Enum.find(without_recording.resources, &(&1.kind == :recording))
    assert {:ok, ^resource, :ready} = RoomRecording.readiness_binding(resource)

    assert {:ok, policy} =
             Authority.commit_candidate(
               context.authority,
               denied,
               Keyword.fetch!(context.options, :deadline_ms)
             )

    assert :ok =
             RoomRecording.prepare_tracks(
               context.recording,
               [],
               Snapshot.interval(policy, :recording)
             )

    assert {:ok, _resource, :ready} = RoomRecording.readiness(context.recording)
    refute_receive {:test_recording_writer_opened, _writer, _source, _stream}, 0
    push(context, context.caller, 1, 0)
    refute_receive {:test_recording_chunk, _stream, _chunk}, 50

    assert {:ok, restored} = Authority.leave(context.authority, context.restricted)

    assert :ok =
             RoomRecording.prepare_tracks(
               context.recording,
               tracks(context),
               Snapshot.interval(restored, :recording)
             )

    assert {:ok, _resource, :preparing} = RoomRecording.readiness(context.recording)
    :ok = :atomics.put(readiness, 1, 0)
    assert {:ok, _resource, :ready} = RoomRecording.readiness(context.recording)
    offer_room(context, context.caller, "connection-egress-2", 2)
    push(context, context.caller, 2, 2)
    assert {:ok, _counts} = RoomMixer.flush_through(context.mixer, 16)
    assert_receive {:test_recording_chunk, "room-track", %{sequence: 0, offset_samples: 16}}
  end

  test "refresh retains pending writers and changed recording permission uses prepared subscriptions" do
    context = start_context()

    assert {:ok, prepared} =
             RoomRecording.prepare_policy(
               context.recording,
               context.candidate,
               tracks(context),
               context.options
             )

    assert_receive {:test_recording_writer_opened, source, source, _stream}
    assert {:ok, base} = Authority.admit(context.authority, context.observer)
    resource = Enum.find(prepared.resources, &(&1.kind == :recording))
    assert {:error, :unavailable} = RoomRecording.readiness_binding(resource)

    assert {:ok, candidate} =
             Authority.preview_presence(
               context.authority,
               MapSet.put(base.present_participant_ids, context.joining)
             )

    assert {:ok, refreshed} =
             RoomRecording.prepare_policy(
               context.recording,
               candidate,
               tracks(context),
               context.options
             )

    assert refreshed.token == prepared.token
    refute_receive {:test_recording_writer_opened, _caller, _source, _stream}
    assert {:ok, _} = Authority.admit(context.authority, context.joining)

    assert {:ok, denied} =
             Authority.preview_presence(
               context.authority,
               MapSet.put(candidate.snapshot.present_participant_ids, context.restricted)
             )

    next_options = Keyword.put(context.options, :attempt_id, "deny-recording")

    assert {:ok, prepared_denial} =
             RoomRecording.prepare_policy(context.recording, denied, [], next_options)

    assert Enum.any?(
             prepared_denial.resources,
             &(&1.kind == :recording_subscription and
                 match?({_id, :prepared_policy, _token}, &1.binding))
           )

    assert {:ok, _} = Authority.admit(context.authority, context.restricted)

    for resource <- prepared_denial.resources do
      assert {:ok, ^resource, :ready} = resource.adapter.readiness_binding(resource)
    end

    push(context, context.caller, 1, 0)
    refute_receive {:test_recording_chunk, _stream, _chunk}
  end

  test "an unchanged room-track writer retains its exact readiness descriptor" do
    context = start_context(room_track_only: true)
    current = Authority.snapshot(context.authority)

    assert {:ok, candidate} =
             Authority.preview_presence(context.authority, current.present_participant_ids)

    assert {:ok, live, :ready} = RoomRecording.readiness(context.recording)

    assert {:ok, prepared} =
             RoomRecording.prepare_policy(context.recording, candidate, [], context.options)

    assert live in prepared.resources
    assert :ok = RoomRecording.discard_policy(context.recording, prepared.token)
    assert {:ok, ^live, :ready} = RoomRecording.readiness(context.recording)
  end

  test "an adopted descriptor refreshes readiness for a later unaffected policy" do
    readiness = :atomics.new(1, [])
    context = start_context(readiness: readiness)

    assert {:ok, first} =
             RoomRecording.prepare_policy(
               context.recording,
               context.candidate,
               tracks(context),
               context.options
             )

    assert {:ok, base} = Authority.admit(context.authority, context.joining)
    live = Enum.find(first.resources, &(&1.kind == :recording))

    assert {:ok, candidate} =
             Authority.preview_presence(
               context.authority,
               MapSet.put(base.present_participant_ids, context.observer)
             )

    :ok = :atomics.put(readiness, 1, 2)
    options = Keyword.put(context.options, :attempt_id, "unaffected-recording")

    assert {:ok, prepared} =
             RoomRecording.prepare_policy(context.recording, candidate, tracks(context), options)

    assert live in prepared.resources
    assert {:ok, ^live, :preparing} = RoomRecording.readiness_binding(live)
    :ok = :atomics.put(readiness, 1, 0)
    assert {:ok, ^live, :ready} = RoomRecording.readiness_binding(live)
    assert {:ok, _snapshot} = Authority.admit(context.authority, context.observer)
    assert {:ok, ^live, :ready} = RoomRecording.readiness_binding(live)
  end

  test "losing the mixer terminates the recorder even while a policy is prepared" do
    context = start_context()

    assert {:ok, _prepared} =
             RoomRecording.prepare_policy(
               context.recording,
               context.candidate,
               tracks(context),
               context.options
             )

    monitor = Process.monitor(context.recording)
    recording = context.recording
    stop_supervised!({RoomMixer, context.identity.incarnation_id})

    assert_receive {:DOWN, ^monitor, :process, ^recording,
                    {:shutdown, {:room_mixer_unavailable, _reason}}},
                   1_000
  end

  test "losing a required writer after collection invalidates policy adoption" do
    writer = start_supervised!({Agent, fn -> :writer end})
    context = start_context(resource_instance: writer)

    assert {:ok, prepared} =
             RoomRecording.prepare_policy(
               context.recording,
               context.candidate,
               tracks(context),
               context.options
             )

    recording = context.recording
    token = prepared.token
    stop_supervised!(Agent)
    assert_receive {:vxpipe_recording_policy_failed, ^recording, ^token}, 1_000

    assert {:error, :policy_not_ready} =
             Enforcer.apply(recording, context.candidate.snapshot, 1_000)

    assert :ok = RoomRecording.discard_policy(recording, token)
  end

  defp attach_caller(context, connection) do
    identity = context.identity

    assert :ok =
             Vxpipe.CallEngine.ProcessNames.register({identity.tenant_id, identity.room_id}, nil)

    RoomRecording.input_connection(
      identity.incarnation_id,
      context.recording_token,
      :attach,
      context.caller,
      connection
    )
  end

  defp tracks(context), do: Enum.sort([track(context.caller), track(context.joining)])
  defp track(id), do: {:individual_track, id, "connection-#{id}", "track-#{id}"}

  defp offer_room(context, source, connection_id, timestamp_ms) do
    Process.put(:egress_clock_ms, timestamp_ms)
    assert {:ok, handoff} = RoomMixer.open_recording_egress(context.mixer, connection_id)

    frame = %EgressAcceptedFrame{
      tenant_id: context.identity.tenant_id,
      room_id: context.identity.room_id,
      incarnation_id: context.identity.incarnation_id,
      source_participant_id: source,
      connection_id: connection_id,
      sample_rate: 8_000,
      channels: 1,
      origin: :room,
      payload: <<1::little-signed-16, 2::little-signed-16>>
    }

    assert :ok = EgressHandoff.offer(handoff, frame)
    _ = :sys.get_state(context.mixer)
    :ok
  end

  defp push(context, id, sequence, timestamp, mode \\ nil) do
    {:individual_track, ^id, connection, input} = mode || track(id)
    policy = Authority.snapshot(context.authority)

    frame =
      struct!(
        NormalizedFrame,
        Map.merge(context.identity, %{
          source_participant_id: id,
          connection_id: connection,
          track_id: input,
          sequence_number: sequence,
          timestamp: timestamp,
          policy_revision: Snapshot.interval(policy, :audio_input, id),
          sample_rate: 8_000,
          channels: 1,
          payload: <<1::little-signed-16, 2::little-signed-16>>
        })
      )

    assert :ok = RoomMixer.push(context.mixer, frame)
    assert {:ok, _counts} = RoomMixer.flush_through(context.mixer, timestamp)
  end

  defp start_context(writer_options \\ []) do
    {room_track_only?, writer_options} = Keyword.pop(writer_options, :room_track_only, false)
    suffix = Integer.to_string(System.unique_integer([:positive, :monotonic]))
    incarnation = "recording-preparation-#{suffix}"

    human = %{
      type: "human",
      connection: %{service: "web", mode: "receive", admission: "transfer"}
    }

    participants = Map.new(["caller", "joining", "observer", "restricted"], &{&1, human})
    participants = put_in(participants, ["caller", :connection, :admission], "start_call")
    participants = put_in(participants, ["joining", :connection, :admission], "start_call")

    participants =
      participants
      |> put_in(["observer", :while_present], %{save_transcripts: false})
      |> put_in(["restricted", :while_present], %{record_audio: false})

    assert {:ok, flow} =
             FlowDefinition.new(
               %{
                 schema_version: FlowDefinition.schema_version(),
                 media_policy: %{record_audio: true},
                 incoming_call: %{caller: "caller", handled_by: "joining"},
                 defaults: %{
                   model_type: "llm",
                   capabilities: %{text_to_speech: %{provider: "morse", model: "morse"}}
                 },
                 participants: participants,
                 limits: %{max_duration_ms: 60_000}
               },
               resource_id: "recording-preparation",
               revision: 1
             )

    assert {:ok, invocation} =
             CallInvocation.new(
               %{
                 flow: %{id: "recording-preparation", revision: 1},
                 initial_variables: %{},
                 transport: %{type: "web"}
               },
               tenant_id: "tenant-recording",
               actor_id: "actor-recording",
               call_id: "call-#{suffix}",
               room_id: "room-#{suffix}"
             )

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(flow, invocation, %{
               host_tools: %{}
             })

    authority =
      start_supervised!(
        Supervisor.child_spec({Authority, plan: plan, incarnation_id: incarnation},
          significant: false
        )
      )

    identities =
      Map.new([:caller, :joining, :observer, :restricted], fn key ->
        {key, Map.fetch!(plan.participants, Atom.to_string(key)).participant_id}
      end)

    writer_options =
      case Keyword.get(writer_options, :fail_mode) do
        :returning ->
          Keyword.put(
            writer_options,
            :fail_mode,
            {:individual_track, identities.caller, "returning", "microphone"}
          )

        _ ->
          writer_options
      end

    assert {:ok, base} = Authority.admit(authority, identities.caller)
    identity = %{tenant_id: plan.tenant_id, room_id: plan.room_id, incarnation_id: incarnation}
    recording_token = make_ref()

    mixer =
      start_supervised!(
        {RoomMixer,
         Map.to_list(identity) ++
           [
             recording_caller: :standalone,
             recording_token: recording_token,
             sample_rate: 8_000,
             channels: 1,
             frame_samples: 2,
             maximum_buffered_timestamps: 4,
             maximum_sink_frames: 4,
             clock: fn -> Process.get(:egress_clock_ms, 0) end,
             clock_origin_ms: 0
           ]}
      )

    assert {:ok, ^base} = Authority.register_enforcer(authority, mixer)

    recording =
      start_supervised!(
        {RoomRecording,
         Map.to_list(identity) ++
           [
             call_id: plan.call_id,
             name: RoomRecording.ref(incarnation),
             mixer: mixer,
             recording_token: recording_token,
             targets:
               if(room_track_only?,
                 do: [:room_track],
                 else: [
                   :room_track,
                   {:individual_tracks, [identities.caller, identities.joining]}
                 ]
               ),
             writer: {TestRecordingWriter, Keyword.put(writer_options, :observer, self())},
             maximum_pull_frames: 4
           ]}
      )

    unless room_track_only? do
      assert :ok =
               RoomRecording.prepare_tracks(
                 recording,
                 [track(identities.caller), :room_track],
                 Snapshot.interval(base, :recording)
               )
    end

    assert_receive {:test_recording_writer_opened, _caller, ^recording, %{mode: :room_track}}

    unless room_track_only? do
      assert_receive {:test_recording_writer_opened, _caller, ^recording,
                      %{mode: {:individual_track, _, _, _}}}
    end

    assert {:ok, candidate} =
             Authority.preview_presence(
               authority,
               MapSet.put(base.present_participant_ids, identities.joining)
             )

    Map.merge(identities, %{
      authority: authority,
      mixer: mixer,
      recording: recording,
      recording_token: recording_token,
      identity: identity,
      candidate: candidate,
      options: [
        owner: self(),
        attempt_id: "recording-policy",
        deadline_ms: System.monotonic_time(:millisecond) + 5_000
      ]
    })
  end
end
