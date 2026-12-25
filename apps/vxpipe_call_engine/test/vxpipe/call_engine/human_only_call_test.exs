defmodule Vxpipe.CallEngine.HumanOnlyCallTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine

  alias Vxpipe.CallEngine.{
    FlowDefinition,
    CallInvocation,
    FlowDefinitionCompiler,
    Error,
    RoomAuthority,
    RoomMixer,
    TestAudioOutputSink,
    TestCallLifecycleTimer,
    TestMediaPolicyEnforcer,
    TestRecordingWriter,
    TestTransferConnection
  }

  alias Vxpipe.CallEngine.Command.{AttachConnection, SendText}
  alias Vxpipe.CallEngine.Media.{MixedFrame, NormalizedFrame}
  alias Vxpipe.CallEngine.MediaPolicy.{Authority, Snapshot}

  setup do
    original = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    settings =
      Keyword.update!(original, :room_mixer, fn mixer ->
        mixer |> Keyword.put(:clock, fn -> 0 end) |> Keyword.put(:clock_origin_ms, 0)
      end)

    Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, settings)

    on_exit(fn ->
      Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, original)
    end)

    :ok
  end

  test "starts two human entries without an agent, mixes audio, and retains call lifecycle" do
    plan = compile_plan()
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    receiver = Map.fetch!(plan.participants, plan.entry_receiver)

    assert caller.kind == :human
    assert receiver.kind == :human
    assert receiver.activation_id == nil

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call(plan,
               call_lifecycle: [
                 readiness_timeout_ms: 30_000,
                 idle_timeout_ms: 15_000,
                 timer: {TestCallLifecycleTimer, [observer: self()]}
               ]
             )

    assert_receive {:test_call_lifecycle_timer_scheduled, maximum_timer, 60_000}
    assert_receive {:test_call_lifecycle_timer_scheduled, readiness_timer, 30_000}
    _ = registered_participant(plan, caller.participant_id)
    _ = registered_participant(plan, receiver.participant_id)

    caller_attachment = attach(plan, room, caller, "conn-human-caller")
    refute_receive {:test_call_lifecycle_timer_cancelled, ^readiness_timer}
    receiver_attachment = attach(plan, room, receiver, "conn-human-receiver")
    Vxpipe.CallEngine.TestCallStartup.await_ready(plan.room_id)
    assert_receive {:test_call_lifecycle_timer_cancelled, ^readiness_timer}

    assert {:ok,
            %{
              clock_origin_ms: clock_origin_ms,
              sample_rate: 16_000,
              channels: 1,
              frame_samples: 320
            }} = CallEngine.room_audio_configuration(caller_attachment)

    assert is_integer(clock_origin_ms)

    assert {:ok, %{clock_origin_ms: ^clock_origin_ms}} =
             CallEngine.room_audio_configuration(receiver_attachment)

    assert {:ok, %{mode: :mix_minus}} =
             CallEngine.room_audio_output_configuration(caller_attachment)

    assert {:ok, %{mode: :mix_minus}} =
             CallEngine.room_audio_output_configuration(receiver_attachment)

    assert [{authority, _value}] =
             Registry.lookup(Vxpipe.CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})

    room_monitor = Process.monitor(authority)

    enforcer = start_supervised!({TestMediaPolicyEnforcer, owner: self(), mode: :ok})

    assert {:ok, %Snapshot{revision: 2}} =
             CallEngine.register_room_audio_enforcer(caller_attachment, enforcer)

    assert_receive {:media_policy_applied, ^enforcer, %Snapshot{revision: 2}}

    state = :sys.get_state(authority)
    assert state.text_capability == nil
    assert state.text_capability_required? == false

    mixer = RoomMixer.whereis(room.incarnation_id)
    assert %{policy_revision: 2} = RoomMixer.stats(mixer)

    caller_output =
      subscribe(caller_attachment, plan, room, caller.participant_id, "caller-output")

    receiver_output =
      subscribe(receiver_attachment, plan, room, receiver.participant_id, "receiver-output")

    caller_audio = :binary.copy(<<100::little-signed-16>>, 320)
    receiver_audio = :binary.copy(<<200::little-signed-16>>, 320)

    assert :ok =
             CallEngine.push_room_audio(
               caller_attachment,
               normalized_frame(plan, room, caller.participant_id, caller_audio)
             )

    assert :ok =
             CallEngine.push_room_audio(
               receiver_attachment,
               normalized_frame(plan, room, receiver.participant_id, receiver_audio)
             )

    assert {:ok, %{delivered: 2}} = RoomMixer.flush_through(mixer, 0)

    assert_mix(
      CallEngine.take_room_audio(caller_output, 1),
      receiver.participant_id,
      receiver_audio
    )

    assert_mix(
      CallEngine.take_room_audio(receiver_output, 1),
      caller.participant_id,
      caller_audio
    )

    command = send_command(plan, room, caller, "conn-human-caller")
    assert {:error, %Error{code: :agent_not_ready}} = TestTransferConnection.send_text(command)

    :ok = TestCallLifecycleTimer.fire(maximum_timer)

    assert_receive {:DOWN, ^room_monitor, :process, ^authority,
                    {:shutdown, :maximum_duration_reached}}
  end

  test "does not start a recorder for an opted-out or unspecified call with storage" do
    for policy <- [%{}, %{media_policy: %{record_audio: false}}] do
      plan = compile_plan(policy)

      assert {:ok, room} =
               Vxpipe.CallEngine.TestCallStartup.start_call(plan,
                 recording: [
                   enabled: true,
                   targets: [:room_track],
                   maximum_pull_frames: 4,
                   writer: {TestRecordingWriter, [observer: self()]}
                 ]
               )

      assert GenServer.whereis(Vxpipe.CallEngine.RoomRecording.ref(room.incarnation_id)) == nil
      assert :ok = CallEngine.end_call(plan.tenant_id, plan.room_id, room.incarnation_id)
    end
  end

  test "records a named caller track in an opted-in room" do
    plan = compile_plan(%{media_policy: %{record_audio: true}})

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call(plan,
               call_lifecycle: [
                 readiness_timeout_ms: 30_000,
                 idle_timeout_ms: 15_000,
                 timer: {TestCallLifecycleTimer, [observer: self()]}
               ],
               recording: [
                 enabled: true,
                 targets: [{:individual_participants, ["caller"]}],
                 writer: {TestRecordingWriter, [observer: self()]},
                 maximum_pull_frames: 4
               ]
             )

    assert_receive {:test_call_lifecycle_timer_scheduled, maximum_timer, 60_000}
    assert_receive {:test_call_lifecycle_timer_scheduled, _readiness_timer, 30_000}

    [{authority, _value}] =
      Registry.lookup(Vxpipe.CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})

    room_monitor = Process.monitor(authority)

    caller = Map.fetch!(plan.participants, plan.entry_caller)
    receiver = Map.fetch!(plan.participants, plan.entry_receiver)
    caller_sink = start_supervised!({TestAudioOutputSink, observer: self()})

    caller_attachment =
      attach(plan, room, caller, "conn-recording-caller", caller_sink)

    assert_receive {:test_audio_recording_bound, ^caller_sink, _handoff}
    receiver_attachment = attach(plan, room, receiver, "conn-recording-receiver")
    Vxpipe.CallEngine.TestCallStartup.await_ready(plan.room_id)

    caller_audio = :binary.copy(<<100::little-signed-16>>, 320)
    receiver_audio = :binary.copy(<<200::little-signed-16>>, 320)

    assert :ok =
             CallEngine.push_room_audio(
               caller_attachment,
               normalized_frame(
                 plan,
                 room,
                 caller.participant_id,
                 caller_audio,
                 "conn-recording-caller"
               )
             )

    assert :ok =
             CallEngine.push_room_audio(
               receiver_attachment,
               normalized_frame(
                 plan,
                 room,
                 receiver.participant_id,
                 receiver_audio,
                 "conn-recording-receiver"
               )
             )

    mixer = RoomMixer.whereis(room.incarnation_id)
    assert {:ok, %{delivered: 1}} = RoomMixer.flush_through(mixer, 0)

    assert_receive {:test_recording_writer_opened, _caller, recording, individual_stream}
    assert individual_stream.participant_key == "caller"
    assert individual_stream.reconnection == 0
    assert individual_stream.call_id == plan.call_id
    assert individual_stream.incarnation_id == room.incarnation_id

    assert individual_stream.mode ==
             {:individual_track, caller.participant_id, "conn-recording-caller", "embedded"}

    individual_stream_id = individual_stream.stream_id
    assert_receive {:test_recording_chunk, ^individual_stream_id, individual_chunk}
    assert individual_chunk.payload == caller_audio

    recording_monitor = Process.monitor(recording)
    Process.exit(recording, :kill)
    assert_receive {:DOWN, ^recording_monitor, :process, ^recording, :killed}

    snapshot = RoomAuthority.snapshot(plan.tenant_id, plan.room_id)
    assert snapshot.incarnation_id == room.incarnation_id

    :ok = TestCallLifecycleTimer.fire(maximum_timer)

    assert_receive {:DOWN, ^room_monitor, :process, ^authority,
                    {:shutdown, :maximum_duration_reached}}
  end

  for previous <- [:detached, :connected] do
    @previous previous
    test "records the receiver's next connection while the first is #{@previous}" do
      {plan, room, receiver, first} = recorded_receiver()
      mixer = RoomMixer.whereis(room.incarnation_id)
      assert_receive {:test_recording_writer_opened, _, recording, original}
      assert original.reconnection == 0
      first_id = original.stream_id

      audio = :binary.copy(<<100::little-signed-16>>, 320)
      frame = normalized_frame(plan, room, receiver.participant_id, audio, "first")
      assert :ok = CallEngine.push_room_audio(first, frame)
      assert {:ok, _} = RoomMixer.flush_through(mixer, 0)
      assert_receive {:test_recording_chunk, ^first_id, %{payload: ^audio, offset_samples: 0}}

      if @previous == :detached do
        command = attach_command(plan, room, receiver, "first")

        assert :ok =
                 TestTransferConnection.run(command, fn ->
                   RoomAuthority.detach_connection(first.room_authority, command, self())
                 end)

        policy = Authority.whereis(room.incarnation_id)
        present = Authority.snapshot(policy).present_participant_ids
        assert {:ok, refresh} = Authority.preview_presence(policy, present)
        participant = receiver.participant_id

        assert {:error,
                %{kind: :media_connection, scope: {:participant, ^participant}, reason: :missing}} =
                 CallEngine.Readiness.Preparation.run(first.room_authority, refresh)
      end

      second = attach_replacement(plan, room, receiver)
      answer = :binary.copy(<<200::little-signed-16>>, 320)
      next = normalized_frame(plan, room, receiver.participant_id, answer, "second")
      assert :ok = CallEngine.push_room_audio(second, %{next | timestamp: 640})

      if @previous == :connected do
        assert :ok =
                 CallEngine.push_room_audio(first, %{frame | timestamp: 640, sequence_number: 2})
      end

      assert {:ok, _} = RoomMixer.flush_through(mixer, 640)
      assert_receive {:test_recording_writer_opened, _, ^recording, replacement}
      assert replacement.participant_key == "receiver"

      assert replacement.mode ==
               {:individual_track, receiver.participant_id, "second", "embedded"}

      assert replacement.reconnection == 1
      second_id = replacement.stream_id

      assert_receive {:test_recording_chunk, ^second_id,
                      %{payload: ^answer, offset_samples: 640, sequence: 0}}

      if @previous == :connected do
        assert_receive {:test_recording_chunk, ^first_id,
                        %{payload: ^audio, offset_samples: 640, sequence: 1}}
      end

      assert %{streams: 2, rejected_chunks: 0} = CallEngine.RoomRecording.stats(recording)
      refute Map.has_key?(recording_closure(plan, room), "recording_capture_failed")
    end
  end

  test "a busy recorder cannot stall an already authorized replacement connection" do
    {plan, room, receiver, _first} = recorded_receiver()
    assert_receive {:test_recording_writer_opened, _, recording, %{reconnection: 0}}
    command = attach_command(plan, room, receiver, "second")
    sink = start_supervised!({TestAudioOutputSink, observer: self()}, id: :replacement)

    connection =
      start_supervised!(
        {TestTransferConnection, command: command, output: sink, observer: self()},
        id: :returning_staff
      )

    :ok = :sys.suspend(recording)

    second =
      try do
        attachment = Task.async(fn -> GenServer.call(connection, :attach) end)
        assert {:ok, {:ok, second}} = Task.yield(attachment, 400)
        second
      after
        :ok = :sys.resume(recording)
      end

    audio = :binary.copy(<<100::little-signed-16>>, 320)
    frame = normalized_frame(plan, room, receiver.participant_id, audio, "second")
    assert :ok = CallEngine.push_room_audio(second, frame)
    assert {:ok, _} = RoomMixer.flush_through(RoomMixer.whereis(room.incarnation_id), 0)
    assert_receive {:test_recording_writer_opened, _, ^recording, %{reconnection: 1}}
    assert %{streams: 2, rejected_chunks: 0} = CallEngine.RoomRecording.stats(recording)
    refute Map.has_key?(recording_closure(plan, room), "recording_capture_failed")
  end

  test "an unresponsive recorder at the cutoff cannot report a complete recording" do
    {plan, room, receiver, _first} = recorded_receiver()
    assert_receive {:test_recording_writer_opened, _, recording, %{reconnection: 0}}
    second = attach_replacement(plan, room, receiver)

    frame =
      normalized_frame(
        plan,
        room,
        receiver.participant_id,
        :binary.copy(<<100::little-signed-16>>, 320),
        "second"
      )

    monitor = Process.monitor(recording)
    :ok = :sys.suspend(recording)

    try do
      assert :ok = CallEngine.push_room_audio(second, frame)
      assert {:ok, _} = RoomMixer.flush_through(RoomMixer.whereis(room.incarnation_id), 0)
      closure = recording_closure(plan, room)
      assert closure["recording_capture_failed"] == true
    after
      try do
        :sys.resume(recording)
      catch
        :exit, _ -> :ok
      end

      assert_receive {:DOWN, ^monitor, :process, ^recording, _}, 1_000
    end
  end

  test "a replacement writer first needed during shutdown reports failure before closure" do
    clock = :atomics.new(1, [])
    app = CallEngine.Application
    settings = Application.fetch_env!(:vxpipe_call_engine, app)

    Application.put_env(
      :vxpipe_call_engine,
      app,
      Keyword.update!(settings, :room_mixer, fn mixer ->
        Keyword.merge(mixer,
          clock: fn -> :atomics.get(clock, 1) end,
          schedule: fn _, _, _ -> make_ref() end
        )
      end)
    )

    {plan, room, receiver, _first} = recorded_receiver(fail_replacement: true)
    assert_receive {:test_recording_writer_opened, _, recording, %{reconnection: 0}}
    second = attach_replacement(plan, room, receiver)
    audio = :binary.copy(<<100::little-signed-16>>, 320)
    frame = normalized_frame(plan, room, receiver.participant_id, audio, "second")
    assert :ok = CallEngine.push_room_audio(second, frame)
    assert %{streams: 1, rejected_chunks: 0} = CallEngine.RoomRecording.stats(recording)

    :ok = :atomics.put(clock, 1, 20)
    closure = recording_closure(plan, room)
    assert_receive {:test_recording_writer_rejected, {:individual_track, _, "second", "embedded"}}
    assert closure["recording_capture_failed"] == true
  end

  test "a replacement writer failure survives in the archive even when history is complete" do
    {plan, room, receiver, _first} = recorded_receiver(fail_replacement: true)
    mode = {:individual_track, receiver.participant_id, "second", "embedded"}
    assert_receive {:test_recording_writer_opened, _, recording, %{reconnection: 0}}
    second = attach_replacement(plan, room, receiver)
    audio = :binary.copy(<<100::little-signed-16>>, 320)
    frame = normalized_frame(plan, room, receiver.participant_id, audio, "second")
    assert :ok = CallEngine.push_room_audio(second, frame)
    assert {:ok, _} = RoomMixer.flush_through(RoomMixer.whereis(room.incarnation_id), 0)
    assert_receive {:test_recording_writer_rejected, ^mode}
    assert %{streams: 1, rejected_chunks: 1} = CallEngine.RoomRecording.stats(recording)
    assert recording_closure(plan, room)["recording_capture_failed"] == true
  end

  defp recorded_receiver(options \\ []) do
    plan = compile_plan(%{media_policy: %{record_audio: true}})
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    receiver = Map.fetch!(plan.participants, plan.entry_receiver)
    failure = :atomics.new(1, [])
    if options[:fail_replacement], do: :atomics.put(failure, 1, 1)
    mode = {:individual_track, receiver.participant_id, "second", "embedded"}
    writer = {TestRecordingWriter, [observer: self(), failure: failure, fail_mode: mode]}

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call(plan,
               archive: [
                 enabled: true,
                 writer: {CallEngine.TestCollectingArchiveWriter, self()},
                 maximum_pending_facts: 64,
                 retry_delay_ms: 5,
                 drain_timeout_ms: 1_000
               ],
               recording: [
                 enabled: true,
                 targets: [{:individual_participants, ["receiver"]}],
                 writer: writer,
                 maximum_pull_frames: 4
               ]
             )

    attach(plan, room, caller, "caller")
    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    first = attach(plan, room, receiver, "first", sink)
    Vxpipe.CallEngine.TestCallStartup.await_ready(plan.room_id)
    {plan, room, receiver, first}
  end

  defp attach_replacement(plan, room, receiver) do
    sink = start_supervised!({TestAudioOutputSink, observer: self()}, id: :replacement)
    attach(plan, room, receiver, "second", sink)
  end

  defp recording_closure(plan, room) do
    assert :ok = CallEngine.end_call(plan.tenant_id, plan.room_id, room.incarnation_id)
    assert_receive {:test_archive_fact, %{kind: :archive_stream_closed, payload: payload}}, 1_000
    assert payload["incomplete"] == false
    payload
  end

  defp compile_plan(overrides \\ %{}) do
    room_id = unique_id("room-human-only")

    input = %{
      schema_version: FlowDefinition.schema_version(),
      wait_sounds: %{call_setup: nil},
      incoming_call: %{caller: "caller", handled_by: "receiver"},
      defaults: %{model_type: "llm", capabilities: %{}},
      call_variables: %{sections: %{}},
      participants: %{
        "caller" => human_participant(),
        "receiver" => human_participant()
      },
      limits: %{max_duration_ms: 60_000}
    }

    assert {:ok, flow} =
             FlowDefinition.new(Map.merge(input, overrides),
               resource_id: "human-only",
               revision: 1
             )

    assert {:ok, invocation} =
             CallInvocation.new(
               %{
                 flow: %{id: "human-only", revision: 1},
                 initial_variables: %{},
                 transport: %{type: "web"}
               },
               tenant_id: "tenant-human-only",
               actor_id: "actor-human-only",
               call_id: unique_id("call-human-only"),
               room_id: room_id
             )

    registries = %{host_tools: %{}}
    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, registries)
    plan
  end

  defp human_participant do
    %{
      type: "human",
      connection: %{service: "web", mode: "receive", admission: "start_call"}
    }
  end

  defp attach(plan, room, participant, connection_id, output_sink \\ nil) do
    command = attach_command(plan, room, participant, connection_id)
    assert {:ok, attachment} = TestTransferConnection.attach(command, output_sink)
    attachment
  end

  defp attach_command(plan, room, participant, connection_id) do
    assert {:ok, command} =
             AttachConnection.new(
               tenant_id: plan.tenant_id,
               actor_id: plan.actor_id,
               room_id: plan.room_id,
               incarnation_id: room.incarnation_id,
               participant_id: participant.participant_id,
               connection_id: connection_id,
               deadline: DateTime.add(DateTime.utc_now(), 5, :second)
             )

    command
  end

  defp subscribe(attachment, plan, room, participant_id, id) do
    assert {:ok, subscription} =
             CallEngine.subscribe_room_audio(attachment,
               id: id,
               tenant_id: plan.tenant_id,
               room_id: plan.room_id,
               incarnation_id: room.incarnation_id,
               recipient_participant_id: participant_id,
               mode: :mix_minus,
               subscriber: self()
             )

    subscription
  end

  defp normalized_frame(plan, room, source_participant_id, payload, connection_id \\ nil) do
    policy = room.incarnation_id |> Authority.whereis() |> Authority.snapshot()

    %NormalizedFrame{
      tenant_id: plan.tenant_id,
      room_id: plan.room_id,
      incarnation_id: room.incarnation_id,
      source_participant_id: source_participant_id,
      connection_id: connection_id || "connection-#{source_participant_id}",
      track_id: "embedded",
      sequence_number: 1,
      timestamp: 0,
      policy_revision: Snapshot.interval(policy, :audio_input, source_participant_id),
      sample_rate: 16_000,
      channels: 1,
      payload: payload
    }
  end

  defp send_command(plan, room, caller, connection_id) do
    assert {:ok, command} =
             SendText.new(
               tenant_id: plan.tenant_id,
               actor_id: plan.actor_id,
               room_id: plan.room_id,
               incarnation_id: room.incarnation_id,
               participant_id: caller.participant_id,
               connection_id: connection_id,
               correlation_id: unique_id("turn-human-only"),
               content: "Is an agent here?",
               deadline: DateTime.add(DateTime.utc_now(), 5, :second)
             )

    command
  end

  defp registered_participant(plan, participant_id) do
    [{pid, _value}] =
      Registry.lookup(
        Vxpipe.CallEngine.RoomRegistry,
        {:participant_supervisor, plan.tenant_id, plan.room_id, participant_id}
      )

    _ = :sys.get_state(pid)
    pid
  end

  defp assert_mix(
         {:ok, [%MixedFrame{source_participant_ids: [source_id], payload: payload}]},
         expected_source_id,
         expected_payload
       ) do
    assert source_id == expected_source_id
    assert payload == expected_payload
  end

  defp unique_id(prefix) do
    "#{prefix}-#{System.unique_integer([:positive, :monotonic])}"
  end
end
