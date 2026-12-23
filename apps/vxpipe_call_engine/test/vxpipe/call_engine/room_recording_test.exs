defmodule Vxpipe.CallEngine.RoomRecordingTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.Media.EgressAcceptedFrame
  alias Vxpipe.CallEngine.Media.NormalizedFrame
  alias Vxpipe.CallEngine.MediaPolicy.{Effective, Enforcer, Snapshot}
  alias Vxpipe.CallEngine.ProcessNames
  alias Vxpipe.CallEngine.Recording.EgressHandoff
  alias Vxpipe.CallEngine.RoomAuthority.{RecordingBinding, State}
  alias Vxpipe.CallEngine.{RoomMixer, RoomRecording, TestRecordingWriter}

  @identity %{
    tenant_id: "tenant-recording",
    call_id: "call-recording",
    room_id: "room-recording",
    incarnation_id: "incarnation-recording"
  }

  test "prepares required track writers before audio and retains them through policy changes" do
    token = make_ref()
    mixer = start_mixer(token)
    :ok = apply_policy(mixer, 0, true)
    recording = start_recording(mixer, token, [:room_track, {:individual_tracks, ["alice"]}])
    assert_receive {:test_recording_writer_opened, _caller, ^recording, %{mode: :room_track}}
    assert {:ok, pending, :preparing} = RoomRecording.readiness(recording)
    alice = {:individual_track, "alice", "connection-alice", "track-alice"}

    assert {:error, :invalid_recording_tracks} =
             RoomRecording.prepare_tracks(recording, [{:individual_track, "bob", "c", "t"}], 0)

    refute_receive {:test_recording_writer_opened, _caller, ^recording, _stream}
    assert :ok = RoomRecording.prepare_tracks(recording, [alice, :room_track], 0)
    assert_receive {:test_recording_writer_opened, _caller, ^recording, %{mode: ^alice}}
    refute_receive {:test_recording_chunk, _stream_id, _chunk}
    assert {:ok, resource, :ready} = RoomRecording.readiness(recording)
    assert resource.kind == :recording
    assert resource.scope == :room
    assert resource.generation == pending.generation
    assert :ok = RoomRecording.prepare_tracks(recording, [alice, :room_track], 0)
    assert {:ok, ^resource, :ready} = RoomRecording.readiness(recording)
    refute_receive {:test_recording_writer_opened, _caller, ^recording, _stream}

    assert :ok = RoomMixer.push(mixer, frame("alice", 1, 0, 0))
    assert {:ok, %{delivered: 1}} = RoomMixer.flush_through(mixer, 0)
    refute_receive {:test_recording_chunk, "room-track", _chunk}
    assert_receive {:test_recording_chunk, _individual, _chunk}
    refute_receive {:test_recording_writer_opened, _caller, ^recording, _stream}
    assert {:ok, ^resource, :ready} = RoomRecording.readiness(recording)

    :ok = apply_policy(mixer, 1, true, transcript_routes: %{})
    assert {:ok, ^resource, :ready} = RoomRecording.readiness(recording)
    :ok = apply_policy(mixer, 2, false)
    assert {:ok, _changed, :preparing} = RoomRecording.readiness(recording)
    assert {:error, :stale_recording_policy} = RoomRecording.prepare_tracks(recording, [alice], 0)

    assert {:error, :recording_not_permitted} =
             RoomRecording.prepare_tracks(recording, [alice, :room_track], 2)

    assert :ok = RoomRecording.prepare_tracks(recording, [], 2)
    assert {:ok, _silent, :ready} = RoomRecording.readiness(recording)

    :ok = apply_policy(mixer, 3, true)
    assert :ok = RoomRecording.prepare_tracks(recording, [alice, :room_track], 3)
    assert {:ok, restored, :ready} = RoomRecording.readiness(recording)
    assert restored.generation == resource.generation
    assert restored.configuration == resource.configuration
    assert restored.policy_interval == 3
    refute_receive {:test_recording_writer_opened, _caller, ^recording, _stream}
  end

  test "a known failed local writer blocks a running recorder" do
    token = make_ref()
    mixer = start_mixer(token)
    :ok = apply_policy(mixer, 0, true)
    readiness = :atomics.new(1, [])
    recording = start_recording(mixer, token, [:room_track], readiness: readiness)
    assert {:ok, resource, :ready} = RoomRecording.readiness(recording)
    :ok = :atomics.put(readiness, 1, 1)
    assert {:ok, ^resource, :failed} = RoomRecording.readiness(recording)
    assert %{streams: 1} = RoomRecording.stats(recording)
  end

  test "malformed writer evidence cannot make a required recording resource ready" do
    token = make_ref()
    mixer = start_mixer(token)
    :ok = apply_policy(mixer, 0, true)

    recording =
      start_recording(mixer, token, [:room_track],
        readiness_reply: {:ok, %{policy_interval: nil}, :ready}
      )

    assert {:ok, _resource, :failed} = RoomRecording.readiness(recording)
  end

  test "a partial preparation retains opened writers and never opens a missing writer on audio" do
    token = make_ref()
    mixer = start_mixer(token)
    :ok = apply_policy(mixer, 0, true)
    alice = {:individual_track, "alice", "connection-alice", "track-alice"}
    bob = {:individual_track, "bob", "connection-bob", "track-bob"}
    failure = :atomics.new(1, [])
    :ok = :atomics.put(failure, 1, 1)

    recording =
      start_recording(mixer, token, [{:individual_tracks, ["alice", "bob"]}],
        failure: failure,
        fail_mode: bob
      )

    assert {:error, :test_open_failed} = RoomRecording.prepare_tracks(recording, [alice, bob], 0)
    assert_receive {:test_recording_writer_opened, _caller, ^recording, %{mode: ^alice}}
    assert_receive {:test_recording_writer_rejected, ^bob}
    assert {:ok, _resource, :preparing} = RoomRecording.readiness(recording)

    :ok = :atomics.put(failure, 1, 0)
    assert :ok = RoomMixer.push(mixer, frame("bob", 1, 0, 0))
    assert {:ok, %{delivered: 1}} = RoomMixer.flush_through(mixer, 0)
    refute_receive {:test_recording_writer_opened, _caller, ^recording, _stream}
    refute_receive {:test_recording_chunk, _stream, _chunk}
    assert %{streams: 1, rejected_chunks: 1} = RoomRecording.stats(recording)

    assert :ok = RoomRecording.prepare_tracks(recording, [alice, bob], 0)
    assert_receive {:test_recording_writer_opened, _caller, ^recording, %{mode: ^bob}}
    refute_receive {:test_recording_writer_opened, _caller, ^recording, _duplicate}
    assert {:ok, _resource, :ready} = RoomRecording.readiness(recording)
    assert :ok = RoomMixer.push(mixer, frame("bob", 2, 2, 0))
    assert {:ok, %{delivered: 1}} = RoomMixer.flush_through(mixer, 2)
    assert_receive {:test_recording_chunk, _stream, %{sequence: 0, offset_samples: 2}}
  end

  test "room-origin egress lands on the room track while participant ingress stays on its own track" do
    recording_token = make_ref()
    mixer = start_mixer(recording_token)
    :ok = apply_policy(mixer, 0, true)

    recording =
      start_supervised!(
        {RoomRecording,
         Map.to_list(@identity) ++
           [
             mixer: mixer,
             recording_token: recording_token,
             targets: [:room_track, {:individual_tracks, ["alice"]}],
             writer: {TestRecordingWriter, [observer: self()]},
             maximum_pull_frames: 2
           ]}
      )

    assert_receive {:test_recording_writer_opened, _caller, ^recording, stream}
    assert stream.stream_id == "room-track"
    assert stream.mode == :room_track
    assert stream.sample_rate == 8_000
    assert stream.channels == 1

    alice = {:individual_track, "alice", "connection-alice", "track-alice"}
    assert :ok = RoomRecording.prepare_tracks(recording, [alice, :room_track], 0)

    assert_receive {:test_recording_writer_opened, _caller, ^recording, individual_stream}

    assert individual_stream.mode == alice
    assert individual_stream.participant_id == "alice"
    assert individual_stream.connection_id == "connection-alice"
    assert individual_stream.track_id == "track-alice"
    assert individual_stream.reconnection == 0

    assert :ok = RoomMixer.push(mixer, frame("alice", 1, 0, 0))
    assert :ok = RoomMixer.push(mixer, frame("bob", 1, 0, 0))
    assert {:ok, handoff} = RoomMixer.open_recording_egress(mixer, "connection-alice")
    assert :ok = EgressHandoff.offer(handoff, egress("alice", "connection-alice", :room))
    assert {:ok, %{delivered: 2}} = RoomMixer.flush_through(mixer, 0)

    assert_receive {:test_recording_chunk, "room-track", room}
    assert room.sequence == 0
    assert room.offset_samples == 0
    assert room.sample_count == 2
    assert room.policy_revision == 0
    assert room.source_participant_ids == ["__room__"]

    assert_receive {:test_recording_chunk, individual_stream_id, individual}
    assert individual_stream_id == individual_stream.stream_id
    assert individual.sequence == 0
    assert individual.offset_samples == 0
    assert individual.source_participant_ids == ["alice"]
    assert decode_samples(individual.payload) == [1_000, 2_000]

    # A denied interval silences every track, including the room track.
    :ok = apply_policy(mixer, 1, false)
    assert :ok = RoomMixer.push(mixer, frame("alice", 2, 2, 1))
    assert :ignored = EgressHandoff.offer(handoff, egress("alice", "connection-alice", :room))
    assert {:ok, %{delivered: 0}} = RoomMixer.flush_through(mixer, 2)
    refute_receive {:test_recording_chunk, "room-track", _chunk}

    :ok = apply_policy(mixer, 2, true)
    Process.put(:egress_clock_ms, 5)
    assert {:ok, handoff2} = RoomMixer.open_recording_egress(mixer, "connection-alice-2")
    assert :ok = RoomMixer.push(mixer, frame("bob", 2, 4, 2))
    assert :ok = EgressHandoff.offer(handoff2, egress("alice", "connection-alice-2", :room))
    assert {:ok, %{delivered: 1}} = RoomMixer.flush_through(mixer, 40)

    refute_receive {:test_recording_writer_opened, _caller, ^recording, %{participant_id: "bob"}}

    assert_receive {:test_recording_chunk, "room-track", resumed}
    assert resumed.sequence == 1
    assert resumed.offset_samples == 40
    assert resumed.policy_revision == 2
    assert resumed.source_participant_ids == ["__room__"]

    assert %{accepted_chunks: 3, rejected_chunks: 0, streams: 2} =
             RoomRecording.stats(recording)
  end

  test "a duplicate room frame on a second connection is counted, not written" do
    recording_token = make_ref()
    mixer = start_mixer(recording_token)
    :ok = apply_policy(mixer, 0, true)

    recording =
      start_supervised!(
        {RoomRecording,
         Map.to_list(@identity) ++
           [
             mixer: mixer,
             recording_token: recording_token,
             targets: [:room_track],
             writer: {TestRecordingWriter, [observer: self()]},
             maximum_pull_frames: 2
           ]}
      )

    assert_receive {:test_recording_writer_opened, _caller, ^recording, %{mode: :room_track}}
    assert {:ok, _resource, :ready} = RoomRecording.readiness(recording)

    assert {:ok, first} = RoomMixer.open_recording_egress(mixer, "connection-first")
    assert {:ok, second} = RoomMixer.open_recording_egress(mixer, "connection-second")
    assert :ok = EgressHandoff.offer(first, egress("alice", "connection-first", :room))
    assert :ok = EgressHandoff.offer(second, egress("alice", "connection-second", :room))
    assert {:ok, %{delivered: 1}} = RoomMixer.flush_through(mixer, 0)

    assert_receive {:test_recording_chunk, "room-track", _chunk}
    refute_receive {:test_recording_chunk, "room-track", _duplicate}

    stats = RoomMixer.stats(mixer)
    assert stats.recording_egress_buffered_timestamps == 0
    assert stats.recording_egress_pending_frames == 0
    assert stats.recording_egress_room_duplicate_frames == 1
  end

  test "a reconnected participant opens a suffixed track without renumbering the first" do
    token = make_ref()
    mixer = start_mixer(token)
    :ok = apply_policy(mixer, 0, true)
    recording = start_recording(mixer, token, [{:individual_tracks, ["alice"]}])
    first = {:individual_track, "alice", "connection-alice", "track-alice"}
    assert :ok = RoomRecording.prepare_tracks(recording, [first], 0)
    assert_receive {:test_recording_writer_opened, _caller, ^recording, first_stream}
    assert first_stream.reconnection == 0

    second = {:individual_track, "alice", "connection-alice-2", "track-alice-2"}
    assert :ok = RoomRecording.prepare_tracks(recording, [first, second], 0)
    assert_receive {:test_recording_writer_opened, _caller, ^recording, second_stream}
    assert second_stream.mode == second
    assert second_stream.reconnection == 1
    assert second_stream.participant_id == "alice"
  end

  describe "a microphone attached after startup" do
    @original {:individual_track, "alice", "connection-alice", "track-alice"}
    @returned {:individual_track, "alice", "new", "microphone"}

    setup context do
      token = make_ref()
      mixer = start_mixer(token)
      :ok = apply_policy(mixer, 0, true)
      failure = :atomics.new(1, [])
      if context[:reject_writer], do: :atomics.put(failure, 1, 1)
      observer = self()

      recording =
        start_supervised!(
          {RoomRecording,
           Map.to_list(@identity) ++
             [
               name: RoomRecording.ref(@identity.incarnation_id),
               on_track_open_failure: fn ->
                 send(observer, :track_open_failure)
                 :ok
               end,
               mixer: mixer,
               recording_token: token,
               targets: [{:individual_tracks, ["alice", "bob"]}],
               writer:
                 {TestRecordingWriter, [observer: self(), failure: failure, fail_mode: @returned]},
               maximum_pull_frames: 2
             ]}
        )

      assert :ok = RoomRecording.prepare_tracks(recording, [@original], 0)
      assert_receive {:test_recording_writer_opened, _, ^recording, %{mode: @original}}
      assert :ok = ProcessNames.register({@identity.tenant_id, @identity.room_id}, nil)
      %{mixer: mixer, recording: recording, failure: failure, token: token}
    end

    test "only a permitted human on the main bridge may add an input after startup", ctx do
      human = %{admission: :main, role: :human, participant_id: "alice"}
      participant = %{participant_id: "alice", while_present: %{record_audio: true}}
      plan = %{media_policy: %{record_audio: true}, participants: %{"staff" => participant}}

      room =
        struct(State,
          snapshot: @identity,
          recording: RecordingBinding.new(room_mixer: [recording_token: ctx.token]),
          participant_transfer_runtime: %{plan: plan},
          startup_ready?: true
        )

      restricted =
        put_in(
          room.participant_transfer_runtime.plan.participants["staff"].while_present.record_audio,
          false
        )

      for {state, connection} <- [
            {%{room | startup_ready?: false}, human},
            {room, %{human | admission: :transfer_preparation}},
            {room, %{human | role: :monitor}},
            {restricted, human}
          ] do
        RecordingBinding.input(state, connection, :attach, "new")
      end

      submit(ctx, "alice", "new", "microphone", 0)
      assert %{rejected_chunks: 1, streams: 1} = RoomRecording.stats(ctx.recording)
      assert :ok = RecordingBinding.input(room, human, :attach, "new")
      submit(ctx, "alice", "new", "microphone", 2)
      assert_receive {:test_recording_writer_opened, _, _, %{mode: @returned, reconnection: 1}}
    end

    test "only the authority with the current room token may register a microphone", ctx do
      task = Task.async(fn -> update_input(ctx, :attach) end)
      assert :ok = Task.await(task)
      assert :ok = update_input(%{ctx | token: make_ref()}, :attach)
      submit(ctx, "alice", "new", "microphone", 0)
      assert %{rejected_chunks: 1, streams: 1} = RoomRecording.stats(ctx.recording)
    end

    test "only the attached speaker and connection can supply one new track", ctx do
      assert :ok = update_input(ctx, :attach)
      submit(ctx, "bob", "new", "microphone", 0)
      submit(ctx, "alice", "other", "microphone", 2)
      submit(ctx, "alice", "new", "microphone", 4)
      assert_receive {:test_recording_writer_opened, _, _, %{mode: @returned, stream_id: stream}}
      assert_receive {:test_recording_chunk, ^stream, %{sequence: 0, offset_samples: 4}}
      submit(ctx, "alice", "new", "other", 6)
      submit(ctx, "alice", "new", "microphone", 8)
      assert_receive {:test_recording_chunk, ^stream, %{sequence: 1, offset_samples: 8}}

      assert %{streams: 2, accepted_chunks: 2, rejected_chunks: 3} =
               RoomRecording.stats(ctx.recording)
    end

    test "two concurrent attachments keep separate tracks and a duplicate cannot add another",
         ctx do
      assert :ok = update_input(ctx, :attach)

      assert :ok =
               RoomRecording.input_connection(
                 @identity.incarnation_id,
                 ctx.token,
                 :attach,
                 "alice",
                 "extra"
               )

      submit(ctx, "alice", "new", "microphone", 0)
      submit(ctx, "alice", "extra", "microphone", 2)
      assert_receive {:test_recording_writer_opened, _, _, %{mode: @returned, reconnection: 1}}

      assert_receive {:test_recording_writer_opened, _, _,
                      %{
                        mode: {:individual_track, "alice", "extra", "microphone"},
                        reconnection: 2
                      }}

      assert :ok = update_input(ctx, :attach)
      submit(ctx, "alice", "new", "other", 4)

      assert %{streams: 3, accepted_chunks: 2, rejected_chunks: 1} =
               RoomRecording.stats(ctx.recording)
    end

    test "exhausting the track limit reports a missing authorized microphone", ctx do
      for id <- 1..127 do
        assert :ok =
                 RoomRecording.input_connection(
                   @identity.incarnation_id,
                   ctx.token,
                   :attach,
                   "alice",
                   "extra-#{id}"
                 )
      end

      assert :ok = update_input(ctx, :attach)
      submit(ctx, "alice", "new", "microphone", 0)
      assert %{rejected_chunks: 1} = RoomRecording.stats(ctx.recording)
      assert_receive :track_open_failure
    end

    test "a refresh in the same interval preserves an attached but silent replacement", ctx do
      assert :ok = update_input(ctx, :attach)
      assert :ok = RoomRecording.prepare_tracks(ctx.recording, [@original], 0)
      submit(ctx, "alice", "new", "microphone", 0)

      assert_receive {:test_recording_writer_opened, _, _, %{mode: @returned, reconnection: 1}}
      assert %{accepted_chunks: 1, rejected_chunks: 0} = RoomRecording.stats(ctx.recording)
    end

    test "a newly authorized interval can prepare the silent replacement explicitly", ctx do
      assert :ok = update_input(ctx, :attach)
      :ok = apply_policy(ctx.mixer, 1, false)
      assert :ok = RoomRecording.prepare_tracks(ctx.recording, [], 1)
      :ok = apply_policy(ctx.mixer, 2, true)
      assert :ok = RoomRecording.prepare_tracks(ctx.recording, [@returned], 2)
      assert_receive {:test_recording_writer_opened, _, _, %{mode: @returned, reconnection: 1}}
      submit(ctx, "alice", "new", "microphone", 0, 2)
      assert %{accepted_chunks: 1, rejected_chunks: 0} = RoomRecording.stats(ctx.recording)
    end

    test "an unused attachment expires on detach and across a recording denial", ctx do
      assert :ok = update_input(ctx, :attach)
      assert :ok = update_input(ctx, :detach)
      submit(ctx, "alice", "new", "microphone", 0)
      assert %{rejected_chunks: 1, streams: 1} = RoomRecording.stats(ctx.recording)

      assert :ok = update_input(ctx, :attach)
      :ok = apply_policy(ctx.mixer, 1, false)
      assert :ok = RoomRecording.prepare_tracks(ctx.recording, [], 1)

      assert :ok =
               RoomMixer.push(ctx.mixer, %{
                 frame("alice", 2, 2, 1)
                 | connection_id: "new",
                   track_id: "microphone"
               })

      assert {:ok, %{delivered: 0}} = RoomMixer.flush_through(ctx.mixer, 2)
      :ok = apply_policy(ctx.mixer, 2, true)
      assert :ok = RoomRecording.prepare_tracks(ctx.recording, [@original], 2)
      submit(ctx, "alice", "new", "microphone", 4, 2)

      assert %{rejected_chunks: 2, streams: 1, accepted_chunks: 0} =
               RoomRecording.stats(ctx.recording)
    end

    @tag reject_writer: true
    test "a missing writer invalidates readiness and reports the lost input once", ctx do
      assert :ok = update_input(ctx, :attach)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          submit(ctx, "alice", "new", "microphone", 0)
          assert_receive {:test_recording_writer_rejected, @returned}
          :ok = :atomics.put(ctx.failure, 1, 0)
          submit(ctx, "alice", "new", "microphone", 2)
          assert %{streams: 1, rejected_chunks: 2} = RoomRecording.stats(ctx.recording)
          assert {:ok, _, :preparing} = RoomRecording.readiness(ctx.recording)
        end)

      assert length(Regex.scan(~r/recording_track_open_failed/, log)) == 1
      assert :ok = RoomRecording.prepare_tracks(ctx.recording, [@original, @returned], 0)
      assert_receive {:test_recording_writer_opened, _, _, %{mode: @returned, stream_id: stream}}
      submit(ctx, "alice", "new", "microphone", 4)
      assert_receive {:test_recording_chunk, ^stream, %{sequence: 0, offset_samples: 4}}
      assert {:ok, _, :ready} = RoomRecording.readiness(ctx.recording)
    end

    defp update_input(ctx, action),
      do:
        RoomRecording.input_connection(
          @identity.incarnation_id,
          ctx.token,
          action,
          "alice",
          "new"
        )

    defp submit(ctx, owner, connection, track, at, revision \\ 0) do
      input = %{frame(owner, at + 1, at, revision) | connection_id: connection, track_id: track}
      assert :ok = RoomMixer.push(ctx.mixer, input)
      assert {:ok, %{delivered: 1}} = RoomMixer.flush_through(ctx.mixer, at)
    end
  end

  for rate <- [16_000, 48_000] do
    @rate rate
    test "a running #{rate} Hz mixer records two separated 20 ms frames at their original offsets" do
      samples = div(@rate, 50)
      token = make_ref()
      mixer = start_mixer(token, @rate, samples)
      :ok = apply_policy(mixer, 0, true)
      recording = start_recording(mixer, token, [{:individual_tracks, ["alice"]}])
      track = {:individual_track, "alice", "connection-alice", "track-alice"}
      assert :ok = RoomRecording.prepare_tracks(recording, [track], 0)
      assert_receive {:test_recording_writer_opened, _, ^recording, stream}
      assert stream.sample_rate == @rate

      for {seq, offset} <- [{1, 0}, {2, samples * 2}] do
        pcm = :binary.copy(<<seq::little-16>>, samples)
        input = %{frame("alice", seq, offset, 0) | sample_rate: @rate, payload: pcm}
        assert :ok = RoomMixer.push(mixer, input)
        assert {:ok, %{delivered: 1}} = RoomMixer.flush_through(mixer, offset)
        assert_receive {:test_recording_chunk, _, chunk}
        assert {chunk.offset_samples, chunk.sample_count, chunk.payload} == {offset, samples, pcm}
      end
    end
  end

  test "the recording tail retains queued and deduplicated tracks without advancing listeners" do
    token = make_ref()
    mixer = start_mixer(token, 8_000, 2, 1)
    :ok = apply_policy(mixer, 0, true)
    options = Map.to_list(@identity) ++ [subscriber: self()]
    recording = Keyword.put(options, :recording_token, token)

    for {id, mode} <- [{"room", :room_track}, {"individual", :individual_tracks}] do
      assert {:ok, _} = RoomMixer.subscribe_recording(mixer, [id: id, mode: mode] ++ recording)
    end

    assert {:ok, listener} =
             RoomMixer.subscribe(
               mixer,
               [id: "listener", recipient_participant_id: "bob", mode: :mix_minus] ++ options
             )

    assert :ok = RoomMixer.push(mixer, frame("alice", 1, 0, 0))
    assert {:ok, %{delivered: 2}} = RoomMixer.flush_through(mixer, 0)
    assert {:ok, [%{timestamp: 0}]} = RoomMixer.take(listener, 1)

    Process.put(:egress_clock_ms, 1)
    assert :ok = RoomMixer.push(mixer, frame("alice", 2, 8, 0))
    assert {:ok, agent} = RoomMixer.open_recording_egress(mixer, "phone")
    assert :ok = EgressHandoff.offer(agent, egress("bob", "phone", :participant))

    for id <- ["primary", "secondary"] do
      assert {:ok, handoff} = RoomMixer.open_recording_egress(mixer, id)
      assert :ok = EgressHandoff.offer(handoff, egress("alice", id, :room))
    end

    assert {:error, :recording_not_authorized} = RoomMixer.recording_tail(mixer, make_ref(), 2)
    assert {:ok, tail} = RoomMixer.recording_tail(mixer, token, 2)
    assert Map.keys(tail) |> Enum.sort() == ["individual", "room"]
    assert [%{timestamp: 8, recording_duplicate_frames: 1}] = Map.fetch!(tail, "room")

    assert [
             %{
               timestamp: 0,
               mode: {:individual_track, "alice", "connection-alice", "track-alice"}
             },
             %{
               timestamp: 8,
               mode: {:individual_track, "alice", "connection-alice", "track-alice"}
             },
             %{timestamp: 8, mode: {:individual_track, "bob", "bob", "agent-egress"}}
           ] = Map.fetch!(tail, "individual")

    assert {:ok, []} = RoomMixer.take(listener, 1)
    assert {:ok, _} = RoomMixer.flush_through(mixer, 8)
    assert {:ok, [%{timestamp: 8}]} = RoomMixer.take(listener, 1)
  end

  defp start_mixer(recording_token, rate \\ 8_000, samples \\ 2, sink_frames \\ 8) do
    options =
      Map.to_list(@identity) ++
        [
          recording_caller: :standalone,
          recording_token: recording_token,
          sample_rate: rate,
          channels: 1,
          frame_samples: samples,
          maximum_buffered_timestamps: 4,
          maximum_sink_frames: sink_frames,
          clock: fn -> Process.get(:egress_clock_ms, 0) end,
          clock_origin_ms: 0,
          register: false
        ]

    start_supervised!({RoomMixer, options})
  end

  defp start_recording(mixer, token, targets, writer_options \\ []) do
    start_supervised!(
      {RoomRecording,
       Map.to_list(@identity) ++
         [
           mixer: mixer,
           recording_token: token,
           targets: targets,
           writer: {TestRecordingWriter, Keyword.put(writer_options, :observer, self())},
           maximum_pull_frames: 2
         ]}
    )
  end

  defp apply_policy(mixer, revision, record_audio?, options \\ []) do
    snapshot = %Snapshot{
      revision: revision,
      present_participant_ids: MapSet.new(["alice", "bob"]),
      effective: %Effective{
        audio_routes: :unrestricted,
        transcript_routes: Keyword.get(options, :transcript_routes, :unrestricted),
        record_audio: record_audio?,
        save_transcripts: true
      }
    }

    Enforcer.apply(mixer, snapshot, 1_000)
  end

  defp frame(source, sequence, timestamp, revision) do
    samples = if source == "alice", do: [1_000, 2_000], else: [3_000, -5_000]

    struct!(NormalizedFrame, %{
      tenant_id: @identity.tenant_id,
      room_id: @identity.room_id,
      incarnation_id: @identity.incarnation_id,
      source_participant_id: source,
      connection_id: "connection-#{source}",
      track_id: "track-#{source}",
      sequence_number: sequence,
      timestamp: timestamp,
      policy_revision: revision,
      sample_rate: 8_000,
      channels: 1,
      origin: :participant,
      payload: encode_samples(samples)
    })
  end

  defp egress(source, connection_id, origin) do
    %EgressAcceptedFrame{
      tenant_id: @identity.tenant_id,
      room_id: @identity.room_id,
      incarnation_id: @identity.incarnation_id,
      source_participant_id: source,
      connection_id: connection_id,
      sample_rate: 8_000,
      channels: 1,
      origin: origin,
      payload: encode_samples([7_000, -7_000])
    }
  end

  defp encode_samples(samples) do
    Enum.reduce(samples, <<>>, fn sample, payload ->
      <<payload::binary, sample::little-signed-16>>
    end)
  end

  defp decode_samples(payload) do
    for <<sample::little-signed-16 <- payload>>, do: sample
  end
end
