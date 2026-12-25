defmodule Vxpipe.CallEngine.RoomRecordingShutdownTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine

  alias Vxpipe.CallEngine.{
    CallInvocation,
    FlowDefinition,
    FlowDefinitionCompiler,
    RoomMixer,
    RoomRecording,
    TestCallLifecycleTimer,
    TestCallStartup,
    TestRecordingWriter
  }

  alias Vxpipe.CallEngine.Media.EgressAcceptedFrame
  alias Vxpipe.CallEngine.MediaPolicy.{Authority, Enforcer}
  alias Vxpipe.CallEngine.Recording.EgressHandoff

  setup context do
    original = Application.fetch_env!(:vxpipe_call_engine, CallEngine.Application)
    observer = self()
    clock = :atomics.new(1, [])

    mixer = [
      sample_rate: 16_000,
      channels: 1,
      frame_samples: 320,
      clock_origin_ms: 0,
      clock: fn -> :atomics.get(clock, 1) end,
      playout_delay_ms: 300,
      maximum_sink_frames: Map.get(context, :sink_frames, 50),
      schedule: fn target, tick, delay ->
        send(observer, {:tick, target, tick, delay})
        make_ref()
      end
    ]

    settings = Keyword.update!(original, :room_mixer, &Keyword.merge(&1, mixer))
    Application.put_env(:vxpipe_call_engine, CallEngine.Application, settings)
    on_exit(fn -> Application.put_env(:vxpipe_call_engine, CallEngine.Application, original) end)
    %{clock: clock}
  end

  test "hangup saves the elapsed goodbye through the cutoff, once and without future samples", %{
    clock: clock
  } do
    {room, caller, mixer} = start_room()
    assert_receive {:tick, ^mixer, tick, 20}
    assert {:ok, handoff} = RoomMixer.open_recording_egress(mixer, "phone", caller)

    assert {:ok, %{sample_rate: 16_000, frame_samples: 320}} =
             RoomMixer.ingress_configuration(mixer)

    :ok = :atomics.put(clock, 1, 64_800)

    for index <- 0..16 do
      assert :ok = EgressHandoff.offer(handoff, egress(room, caller, index))
    end

    :ok = :atomics.put(clock, 1, 65_110)
    send(mixer, tick)
    assert %{recording_egress_buffered_timestamps: 16} = RoomMixer.stats(mixer)

    assert_receive {:test_recording_chunk, "room-track",
                    %{sequence: 0, offset_samples: 1_036_800}}

    assert {:error, :not_room_authority} = RoomRecording.finish(room.incarnation_id, 90_000)
    refute_received {:test_recording_chunk, _, _}
    recording = RoomRecording.whereis(room.incarnation_id)
    monitor = Process.monitor(recording)
    assert :ok = CallEngine.hangup_call(room.tenant_id, room.room_id, room.incarnation_id)
    assert_receive {:DOWN, ^monitor, :process, ^recording, _}, 1_000

    for index <- 1..15 do
      assert_received {:test_recording_chunk, "room-track", chunk}
      assert chunk.sequence == index
      assert chunk.offset_samples == 1_036_800 + index * 320
      expected = if index == 15, do: 160, else: 320
      assert chunk.sample_count == expected
      assert chunk.payload == :binary.copy(<<index::little-16>>, expected)
    end

    refute_received {:test_recording_chunk, _, _}
  end

  test "the duration limit saves only elapsed recording samples", %{clock: clock} do
    {room, caller, mixer} = start_room()
    assert_receive {:test_call_lifecycle_timer_scheduled, {_, _, :max_duration} = timer, limit}

    assert {:ok, monitor} =
             CallEngine.monitor_room(room.tenant_id, room.room_id, room.incarnation_id)

    assert {:ok, handoff} = RoomMixer.open_recording_egress(mixer, "phone", caller)
    :ok = :atomics.put(clock, 1, limit - 20)
    assert :ok = EgressHandoff.offer(handoff, egress(room, caller, 1))
    assert :ok = EgressHandoff.offer(handoff, egress(room, caller, 2))
    assert %{recording_egress_buffered_timestamps: 2} = RoomMixer.stats(mixer)
    :ok = :atomics.put(clock, 1, limit)
    assert :ok = TestCallLifecycleTimer.fire(timer)
    assert_receive {:DOWN, ^monitor, :process, _, {:shutdown, :maximum_duration_reached}}, 1_000
    assert_received {:test_recording_chunk, "room-track", %{sequence: 0, sample_count: 320}}
    refute_received {:test_recording_chunk, _, _}
  end

  @tag sink_frames: 2
  test "remote hangup drains more than one subscription queue of buffered speech", %{clock: clock} do
    {room, caller, mixer} = start_room()
    assert {:ok, handoff} = RoomMixer.open_recording_egress(mixer, "phone", caller)
    for index <- 0..5, do: assert(:ok = EgressHandoff.offer(handoff, egress(room, caller, index)))
    assert %{recording_egress_buffered_timestamps: 6} = RoomMixer.stats(mixer)
    :ok = :atomics.put(clock, 1, 120)
    assert :ok = CallEngine.end_call(room.tenant_id, room.room_id, room.incarnation_id)

    for index <- 0..5 do
      assert_received {:test_recording_chunk, "room-track", %{sequence: ^index}}
    end
  end

  for offered? <- [false, true] do
    test "a denied interval reports only actual suppressed audio, offered=#{offered?}" do
      {room, caller, mixer} = start_room()
      assert {:ok, handoff} = RoomMixer.open_recording_egress(mixer, "phone", caller)
      current = Authority.snapshot(Authority.whereis(room.incarnation_id))

      denial = %{
        current
        | revision: current.revision + 1,
          effective: %{current.effective | record_audio: false}
      }

      assert :ok = Enforcer.apply(mixer, denial, 1_000)

      if unquote(offered?),
        do: assert(:ignored = EgressHandoff.offer(handoff, egress(room, caller, 1)))

      assert :ok = CallEngine.end_call(room.tenant_id, room.room_id, room.incarnation_id)

      assert_receive {:test_archive_fact, %{kind: :archive_stream_closed, payload: payload}},
                     2_000

      assert Map.get(payload, "recording_excluded", false) == unquote(offered?)
    end
  end

  test "revoking recording before hangup discards buffered speech", %{clock: clock} do
    {room, caller, mixer} = start_room()
    assert {:ok, handoff} = RoomMixer.open_recording_egress(mixer, "phone", caller)
    assert :ok = EgressHandoff.offer(handoff, egress(room, caller, 1))
    assert %{recording_egress_buffered_timestamps: 1} = RoomMixer.stats(mixer)
    current = Authority.snapshot(Authority.whereis(room.incarnation_id))

    denial = %{
      current
      | revision: current.revision + 1,
        effective: %{current.effective | record_audio: false}
    }

    assert :ok = Enforcer.apply(mixer, denial, 1_000)
    :ok = :atomics.put(clock, 1, 100)
    assert :ok = CallEngine.end_call(room.tenant_id, room.room_id, room.incarnation_id)
    refute_received {:test_recording_chunk, _, _}

    assert_receive {:test_archive_fact,
                    %{kind: :archive_stream_closed, payload: %{"recording_excluded" => true}}},
                   2_000
  end

  test "an unavailable recorder cannot hold the room open", %{clock: clock} do
    {room, caller, mixer} = start_room()
    assert {:ok, handoff} = RoomMixer.open_recording_egress(mixer, "phone", caller)
    assert :ok = EgressHandoff.offer(handoff, egress(room, caller, 1))
    :ok = :atomics.put(clock, 1, 100)
    recording = RoomRecording.whereis(room.incarnation_id)
    assert :ok = :sys.suspend(recording)

    assert {:ok, monitor} =
             CallEngine.monitor_room(room.tenant_id, room.room_id, room.incarnation_id)

    assert :ok = CallEngine.hangup_call(room.tenant_id, room.room_id, room.incarnation_id)
    assert_receive {:DOWN, ^monitor, :process, _, {:shutdown, :api_hangup}}, 1_000
    refute_received {:test_recording_chunk, _, _}
  end

  defp egress(room, caller, index) do
    %EgressAcceptedFrame{
      tenant_id: room.tenant_id,
      room_id: room.room_id,
      incarnation_id: room.incarnation_id,
      source_participant_id: caller,
      connection_id: "phone",
      sample_rate: 16_000,
      channels: 1,
      origin: :room,
      payload: :binary.copy(<<index::little-16>>, 320)
    }
  end

  defp start_room do
    human = %{
      type: "human",
      connection: %{service: "web", mode: "receive", admission: "start_call"}
    }

    input = %{
      schema_version: FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "receiver"},
      wait_sounds: nil,
      media_policy: %{record_audio: true},
      defaults: %{model_type: "llm", capabilities: %{}},
      participants: %{"caller" => human, "receiver" => human}
    }

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "farewell", revision: 1)

    assert {:ok, invocation} =
             CallInvocation.new(
               %{flow: %{id: "farewell", revision: 1}, transport: %{type: "web"}},
               tenant_id: "tenant",
               actor_id: "actor"
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})

    recording = [
      enabled: true,
      targets: [:room_track, :individual_tracks],
      maximum_pull_frames: 2,
      writer: {TestRecordingWriter, observer: self()}
    ]

    assert {:ok, room} =
             TestCallStartup.start_call(plan,
               recording: recording,
               archive: [
                 enabled: true,
                 writer: {CallEngine.TestCollectingArchiveWriter, self()},
                 maximum_pending_facts: 64,
                 retry_delay_ms: 5,
                 drain_timeout_ms: 1_000
               ],
               call_lifecycle: [timer: {TestCallLifecycleTimer, observer: self()}]
             )

    caller = Map.fetch!(plan.participants, plan.entry_caller)
    {room, caller.participant_id, RoomMixer.whereis(room.incarnation_id)}
  end
end
