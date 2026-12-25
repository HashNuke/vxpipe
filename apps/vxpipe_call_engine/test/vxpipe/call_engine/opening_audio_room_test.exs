defmodule Vxpipe.CallEngine.OpeningAudioRoomTest do
  alias Vxpipe.AgentRuntime.TestDialogue
  use ExUnit.Case, async: false

  @startup_progress [:vxpipe, :call_engine, :startup, :progress]
  @startup_stop [:vxpipe, :call_engine, :startup, :stop]
  @opening_audio_stop_event [:vxpipe, :call_engine, :opening_audio, :stop]

  alias Vxpipe.CallEngine

  alias Vxpipe.CallEngine.{
    FlowDefinition,
    CallInvocation,
    FlowDefinitionCompiler,
    Error,
    RoomAuthority,
    TestAgentRuntimeModelProvider,
    TestAudioOutputSink,
    TestCallLifecycleTimer,
    TestOpeningAudioFetcher,
    TestSpeechToTextTransport,
    TestTextToSpeechTransport,
    TestTransferConnection
  }

  alias Vxpipe.CallEngine.Command.{AttachConnection, SendText}
  alias Vxpipe.CallEngine.Media.AudioFrame
  alias Vxpipe.CallEngine.OpeningAudio.{AssetCache, Download}
  alias Vxpipe.CallEngine.Event.{AgentTurnCompleted, TextOutput}
  alias Vxpipe.AgentRuntime.ModelResponse

  test "starts waiting when release loses readiness after setup initially needed no wait" do
    configure_speech_runtime()
    plan = compile_plan(opening_audio: nil, wait_sounds: %{})
    assert {:ok, room} = CallEngine.TestCallStartup.start_call(plan)
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    command = attach_command(plan, room, caller, "conn-late-startup-wait")

    connection =
      start_supervised!(
        {TestTransferConnection,
         command: command, output: sink, observer: self(), output_preparation_observer: self()}
      )

    assert {:ok, _} = GenServer.call(connection, :attach)
    assert_receive {:test_transfer_output_preparing, output_preparer}, 1_000
    [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
    await_initial_resource_observation(authority, System.monotonic_time(:millisecond) + 1_000)
    refute_receive {:test_audio_output, ^sink, _}, 100

    # Delay the next complete-resource observation, after the output-only probe
    # acknowledges its already usable route. The first release now has to retry.
    :ok = :sys.suspend(authority)

    try do
      send(output_preparer, :complete_output_preparation)
      await_output_probe_result(authority, System.monotonic_time(:millisecond) + 1_000)
      assert :ok = GenServer.call(connection, :defer_readiness)
    after
      :ok = :sys.resume(authority)
    end

    assert_receive {:test_transfer_readiness_waiting, ^connection}, 1_000
    assert_receive {:test_audio_output, ^sink, waiting}, 1_000
    assert waiting.audio_scope == :private
    assert waiting.origin == :room
    assert RoomAuthority.input_admission(plan.tenant_id, plan.room_id) == :opening_audio
    refute_receive {:test_call_ready, _}, 100
    assert :ok = GenServer.call(connection, :complete_readiness)
    # Readiness ends the wait: its queued audio is interrupted, not played out.
    assert_receive {:test_audio_output_interrupt, ^sink, wait_turn, _played}, 1_000
    assert wait_turn == waiting.correlation_id
    await_initial_resource_observation(authority, System.monotonic_time(:millisecond) + 1_000)
    assert_eventually_open(plan)
    refute_receive {:test_call_ready, _}
  end

  # Review 2026-10-06: protection must end when the opening turn fails, not only when it
  # completes; otherwise caller turns queue forever and barge-in never returns.
  test "a failed generated opening releases protection so caller input is processed" do
    configure_speech_runtime()
    configure_agent_runtime_provider()

    plan =
      compile_plan(
        opening_audio: nil,
        agent_text_to_speech: true,
        first_message: %{mode: "generated"}
      )

    caller = Map.fetch!(plan.participants, plan.entry_caller)
    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan)
    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    connection_id = "failed-opening"

    assert {:ok, _} =
             TestTransferConnection.attach(
               attach_command(plan, room, caller, connection_id),
               sink
             )

    assert_receive {:test_tts_transport_started, _voice, _}, 1_000
    assert_receive {:test_agent_runtime_stream, model, _opening_request}, 1_000
    send(model, {:test_agent_runtime_response, {:error, :provider_unavailable}})
    assert_receive {:vxpipe_event, %CallEngine.Event.AgentTurnFailed{}}, 1_000

    assert :ok =
             TestTransferConnection.send_text(
               send_command(plan, room, caller, connection_id, "Are you there?")
             )

    assert_receive {:test_agent_runtime_stream, _model, request}, 1_000

    assert Enum.any?(
             request.messages,
             &(&1.role == :user and JSON.decode!(&1.content)["message"] == "Are you there?")
           )

    end_room(plan, room)
  end

  test "caller text queued behind a failed generated opening is answered" do
    configure_speech_runtime()
    configure_agent_runtime_provider()

    plan =
      compile_plan(
        opening_audio: nil,
        agent_text_to_speech: true,
        first_message: %{mode: "generated"}
      )

    caller = Map.fetch!(plan.participants, plan.entry_caller)
    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan)
    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    connection_id = "failed-opening-queued"

    assert {:ok, _} =
             TestTransferConnection.attach(
               attach_command(plan, room, caller, connection_id),
               sink
             )

    assert_receive {:test_tts_transport_started, _voice, _}, 1_000
    assert_receive {:test_agent_runtime_stream, model, _opening_request}, 1_000

    assert :ok =
             TestTransferConnection.send_text(
               send_command(plan, room, caller, connection_id, "Hello?")
             )

    refute_receive {:test_agent_runtime_stream, _model, _request}, 100
    send(model, {:test_agent_runtime_response, {:error, :provider_unavailable}})
    assert_receive {:vxpipe_event, %CallEngine.Event.AgentTurnFailed{}}, 1_000

    assert_receive {:test_agent_runtime_stream, _model, request}, 1_000

    assert Enum.any?(
             request.messages,
             &(&1.role == :user and JSON.decode!(&1.content)["message"] == "Hello?")
           )

    end_room(plan, room)
  end

  # Wait audio already queued ahead of real time keeps arriving; skip to the matching frame.
  defp await_output(sink, matches?) do
    assert_receive {:test_audio_output, ^sink, frame}, 1_000
    if matches?.(frame), do: frame, else: await_output(sink, matches?)
  end

  defp await_output_probe_result(authority, deadline) do
    {:messages, messages} = Process.info(authority, :messages)

    if Enum.any?(messages, &match?({_reference, {:startup_output, _id, :ok}}, &1)) do
      :ok
    else
      assert System.monotonic_time(:millisecond) < deadline, "output preparation did not finish"

      receive do
      after
        5 -> await_output_probe_result(authority, deadline)
      end
    end
  end

  test "waits for opening TTS readiness when the caller output is already ready" do
    configure_speech_runtime(tts_ready?: false)
    plan = compile_plan(receiver: :human, wait_sounds: %{})
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan)
    assert_receive {:test_tts_transport_started, transport, _connection}, 1_000

    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    command = attach_command(plan, room, caller, "conn-opening-before-tts")
    assert {:ok, _attachment} = TestTransferConnection.attach(command, sink)
    assert_receive {:test_stt_transport_started, _stt, _connection}, 1_000
    [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})

    await_output_observation(
      authority,
      command.connection_id,
      System.monotonic_time(:millisecond) + 1_000
    )

    refute_receive {:test_tts_control, ^transport, _premature_request}, 100
    assert RoomAuthority.input_admission(plan.tenant_id, plan.room_id) == :opening_audio

    TestTextToSpeechTransport.deliver_control(
      transport,
      ~s({"type":"Connected","request_id":"opening-ready"})
    )

    assert_receive {:test_tts_control, ^transport, speak}, 1_000
    assert JSON.decode!(speak) == %{"text" => "This call may be recorded.", "type" => "Speak"}
    assert_receive {:test_tts_control, ^transport, _flush}, 1_000
    assert RoomAuthority.input_admission(plan.tenant_id, plan.room_id) == :opening_audio

    monitor = Process.monitor(authority)
    assert :ok = GenServer.stop(authority, :shutdown)
    assert_receive {:DOWN, ^monitor, :process, ^authority, :shutdown}
  end

  test "reports TTS and opening blockers until actual setup readiness" do
    attach_opening_audio_telemetry()
    configure_speech_runtime(tts_ready?: false)

    configure_opening_audio(
      {:ok, %Download{body: wave(<<1, 0, 2, 0>>), content_type: "audio/wav"}}
    )

    plan =
      compile_plan(
        agent_text_to_speech: true,
        opening_audio: %{
          type: "file_url",
          url: "https://assets.example.test/diagnostic-notice.wav"
        }
      )

    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan)

    [{lifecycle, _}] =
      Registry.lookup(CallEngine.RoomRegistry, {:call_lifecycle, room.incarnation_id})

    refute_received {:test_tts_transport_started, _, _}
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    command = attach_command(plan, room, caller, "diagnostic-opening")
    assert {:ok, _} = TestTransferConnection.attach(command, sink)
    assert_receive {:test_stt_transport_started, _stt, _}, 1_000
    assert_receive {:test_audio_output_finish, ^sink, _}, 1_000

    assert_receive {:opening_audio_telemetry, @startup_progress, _,
                    %{blockers: [:opening_audio]}},
                   1_000

    assert :ok = TestAudioOutputSink.playback_completed(sink)
    assert_receive {:test_tts_transport_started, tts, _}, 1_000
    refute_received {:test_call_ready, _}

    TestTextToSpeechTransport.deliver_control(
      tts,
      ~s({"type":"Connected","request_id":"tts-ready"})
    )

    assert_eventually_open(plan)

    assert_receive {:opening_audio_telemetry, @startup_stop, %{count: 1, duration: duration},
                    %{outcome: :ready, blockers: [], emitter: ^lifecycle}}

    assert duration >= 0
    refute_receive {:opening_audio_telemetry, @startup_stop, _, %{emitter: ^lifecycle}}
    refute_receive {:test_tts_transport_started, _, _}
    refute_receive {:test_stt_transport_started, _, _}
  end

  test "switches from setup wait to transfer wait after actual opening playout" do
    Vxpipe.CallEngine.RoomFormatFixture.configure_48k_room()
    configure_speech_runtime()
    configure_agent_runtime_provider(Vxpipe.CallEngine.TestSelectiveAgentRuntimeModelProvider)
    owner = self()

    configure_opening_audio(fn ->
      send(owner, {:opening_fetch_waiting, self()})

      receive do
        :release_notice ->
          {:ok, %Download{body: wave(<<1, 0, 2, 0>>), content_type: "audio/wav"}}
      end
    end)

    wait_url = "https://assets.example.test/cursor-wait.wav"

    wait_pcm =
      for value <- 100..500//100, into: <<>>, do: :binary.copy(<<value::little-16>>, 960)

    plan =
      compile_plan(
        model: "test:blocked",
        opening_audio: %{type: "file_url", url: "https://assets.example.test/cursor-notice.wav"},
        wait_sounds: %{call_setup: wait_url, transfer_to_agent: wait_url}
      )

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan,
               wait_sound_settings: [
                 fetcher:
                   {TestOpeningAudioFetcher,
                    observer: self(),
                    response: {:ok, %Download{body: wave(wait_pcm), content_type: "audio/wav"}}}
               ]
             )

    refute_received {:test_agent_runtime_model_preparing, _}
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    command = attach_command(plan, room, caller, "conn-opening-cursor")
    assert {:ok, _attachment} = TestTransferConnection.attach(command, sink)
    assert_receive {:opening_fetch_waiting, fetcher}, 1_000
    assert_receive {:test_audio_output, ^sink, first}, 1_000
    assert first.payload == :binary.copy(<<100::little-16>>, 960)
    assert_receive {:test_audio_output, ^sink, second}
    assert second.payload == :binary.copy(<<200::little-16>>, 960)
    # Two wait frames have played when the notice arrives; the pause interrupts the rest.
    assert :ok = TestAudioOutputSink.playback_progress(sink, 40, 40)

    send(fetcher, :release_notice)
    assert_receive {:test_audio_output_interrupt, ^sink, _wait_turn, 40}, 1_000
    notice = await_output(sink, &(&1.payload == <<1, 0, 2, 0>>))
    assert_receive {:test_audio_output_finish, ^sink, notice_turn}
    assert notice_turn == notice.correlation_id
    refute_receive {:test_audio_output, ^sink, _}, 100
    [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
    assert :ok = TestAudioOutputSink.playback_completed(sink)
    assert_receive {:test_agent_runtime_model_preparing, model_preparer}, 1_000
    assert_receive {:test_audio_output, ^sink, resumed}, 1_000
    assert resumed.payload == :binary.copy(<<100::little-16>>, 960)
    refute resumed.command_id == first.command_id
    assert RoomAuthority.input_admission(plan.tenant_id, plan.room_id) == :opening_audio

    assert {%{kind: :entry}, _, _} = RoomAuthority.active_participant(:sys.get_state(authority))

    assert {:ok, {:ignored, :transfer_in_progress}} =
             CallEngine.keypad_input(
               plan.tenant_id,
               plan.room_id,
               room.incarnation_id,
               caller.participant_id,
               "1",
               %{source: :media_stream, event_id: "after-opening"}
             )

    send(model_preparer, :release_test_agent_runtime_model)
    # Readiness ends the wait: its queued audio is interrupted, not played out.
    assert_receive {:test_audio_output_interrupt, ^sink, wait_turn, _played}, 1_000
    assert wait_turn == resumed.correlation_id
    await_initial_resource_observation(authority, System.monotonic_time(:millisecond) + 1_000)
    assert_eventually_open(plan)
    refute_receive {:test_call_ready, _}
  end

  for deadline <- [:readiness, :max_duration] do
    test "#{deadline} stops initial waiting and a pending opening fetch before model construction" do
      configure_speech_runtime()
      configure_agent_runtime_provider(Vxpipe.CallEngine.TestSelectiveAgentRuntimeModelProvider)
      observer = self()

      configure_opening_audio(fn ->
        send(observer, {:opening_fetch_waiting, self()})

        receive do
          :release_notice -> {:ok, %Download{body: wave(<<1, 0>>), content_type: "audio/wav"}}
        end
      end)

      plan =
        compile_plan(
          model: "test:blocked",
          wait_sounds: %{},
          opening_audio: %{
            type: "file_url",
            url: "https://assets.example.test/deadline-notice.wav"
          }
        )

      assert {:ok, room} =
               Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan,
                 call_lifecycle: [
                   readiness_timeout_ms: 30_000,
                   idle_timeout_ms: 15_000,
                   timer: {TestCallLifecycleTimer, [observer: self()]}
                 ]
               )

      assert_receive {:test_call_lifecycle_timer_scheduled, maximum_timer, 60_000}
      assert_receive {:test_call_lifecycle_timer_scheduled, readiness_timer, 30_000}
      refute_received {:test_agent_runtime_model_preparing, _}
      caller = Map.fetch!(plan.participants, plan.entry_caller)
      sink = start_supervised!({TestAudioOutputSink, observer: self()})
      command = attach_command(plan, room, caller, "conn-opening-deadline")
      assert {:ok, _} = TestTransferConnection.attach(command, sink)
      assert_receive {:opening_fetch_waiting, fetcher}, 1_000
      assert_receive {:test_audio_output, ^sink, wait_frame}, 1_000

      workers =
        for worker <- [fetcher, wait_frame.reply_to],
            do: {worker, Process.monitor(worker)}

      [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
      room_monitor = Process.monitor(authority)
      refute_receive {:test_call_lifecycle_timer_cancelled, ^readiness_timer}, 100
      refute_receive {:test_call_lifecycle_timer_scheduled, _, _}, 100

      {timer, reason} =
        case unquote(deadline) do
          :readiness -> {readiness_timer, :startup_readiness_timeout}
          :max_duration -> {maximum_timer, :maximum_duration_reached}
        end

      :ok = TestCallLifecycleTimer.fire(timer)
      assert_receive {:DOWN, ^room_monitor, :process, ^authority, {:shutdown, ^reason}}, 1_000

      for {worker, monitor} <- workers do
        assert_receive {:DOWN, ^monitor, :process, ^worker, _}, 1_000
      end

      refute_receive {:test_call_ready, _}
    end
  end

  for change <- [:preparing, :generation, :policy] do
    test "rechecks #{change} after opening playback before admitting conversation" do
      attach_opening_audio_telemetry()
      configure_speech_runtime()

      configure_opening_audio(
        {:ok, %Download{body: wave(<<1, 0, 2, 0>>), content_type: "audio/wav"}}
      )

      plan =
        compile_plan(
          opening_audio: %{type: "file_url", url: "https://assets.example.test/recheck.wav"}
        )

      assert {:ok, room} = CallEngine.TestCallStartup.start_call(plan)
      caller = Map.fetch!(plan.participants, plan.entry_caller)
      sink = start_supervised!({TestAudioOutputSink, observer: self()})
      command = attach_command(plan, room, caller, "conn-opening-recheck")
      assert {:ok, _} = TestTransferConnection.attach(command, sink)
      assert_receive {:test_audio_output_finish, ^sink, _}, 1_000
      [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
      await_initial_resource_observation(authority, System.monotonic_time(:millisecond) + 1_000)
      connection = TestTransferConnection.run(command, fn -> self() end)
      {:ok, original_binding} = RoomAuthority.readiness_binding(authority)

      case unquote(change) do
        :generation ->
          assert :ok = GenServer.call(connection, :renew_readiness)

        :policy ->
          policy = original_binding.policy_authority

          assert {:ok, _} =
                   CallEngine.MediaPolicy.Authority.leave(policy, caller.participant_id)

          assert {:ok, _} =
                   CallEngine.MediaPolicy.Authority.admit(policy, caller.participant_id)

        :preparing ->
          :ok
      end

      assert :ok = GenServer.call(connection, :defer_readiness)
      flush_startup_progress()
      assert :ok = TestAudioOutputSink.playback_completed(sink)

      assert_receive {:test_transfer_readiness_waiting, ^connection}, 1_000
      await_startup_blocker(:media, System.monotonic_time(:millisecond) + 1_000)
      refute_receive {:test_call_ready, _}, 100
      assert RoomAuthority.input_admission(plan.tenant_id, plan.room_id) == :opening_audio
      assert :ok = GenServer.call(connection, :complete_readiness)
      assert_eventually_open(plan)
      refute_receive {:test_call_ready, _}
      assert {:ok, current_binding} = RoomAuthority.readiness_binding(authority)
      id = caller.participant_id
      assert current_binding.participants[id] == original_binding.participants[id]
      assert current_binding.room == original_binding.room
      assert current_binding.connections == original_binding.connections
    end
  end

  test "a buffered first frame cannot reach a caller removed from the media policy before release" do
    Vxpipe.CallEngine.RoomFormatFixture.configure_48k_room()
    configure_speech_runtime()
    observer = self()

    configure_opening_audio(fn ->
      send(observer, {:fetching_opening, self()})

      receive do
        :finish_fetch -> {:ok, %Download{body: wave(<<1, 0>>), content_type: "audio/wav"}}
      end
    end)

    plan =
      compile_plan(
        opening_audio: %{type: "file_url", url: "https://assets.example.test/policy.wav"}
      )

    assert {:ok, room} = CallEngine.TestCallStartup.start_call(plan)
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    command = attach_command(plan, room, caller, "opening-policy")
    assert {:ok, _} = TestTransferConnection.attach(command, sink)
    assert_receive {:fetching_opening, fetcher}, 1_000

    [{room_pid, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
    state = :sys.get_state(room_pid)
    gate = state.entry_run.playback.gate
    monitor = Process.monitor(room_pid)
    :ok = :sys.suspend(room_pid)

    try do
      # Trace just the gate-to-room readiness message while delivery to the room is paused.
      1 = :erlang.trace(gate, true, [:send])
      send(fetcher, :finish_fetch)

      assert_receive {:trace, ^gate, :send, {:vxpipe_opening_audio_ready, ^gate}, ^room_pid},
                     1_000

      :erlang.trace(gate, false, [:send])

      assert {:ok, _} =
               CallEngine.MediaPolicy.Authority.leave(
                 state.media_policy_authority,
                 caller.participant_id
               )
    after
      :sys.resume(room_pid)
    end

    assert_receive {:DOWN, ^monitor, :process, ^room_pid, :opening_audio_unavailable}, 1_000
    refute_received {:test_audio_output, ^sink, _frame}
  end

  test "a sink completion after its caller leaves records only a failed opening" do
    configure_speech_runtime()
    attach_opening_audio_telemetry()
    configure_opening_audio({:ok, %Download{body: wave(<<1, 0>>), content_type: "audio/wav"}})

    plan =
      compile_plan(
        opening_audio: %{type: "file_url", url: "https://assets.example.test/policy.wav"}
      )

    assert {:ok, room} = CallEngine.TestCallStartup.start_call(plan)
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    command = attach_command(plan, room, caller, "late-policy")
    assert {:ok, _} = TestTransferConnection.attach(command, sink)
    assert_receive {:test_audio_output_finish, ^sink, _}, 1_000

    [{room_pid, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
    monitor = Process.monitor(room_pid)
    policy = :sys.get_state(room_pid).media_policy_authority
    assert {:ok, _} = CallEngine.MediaPolicy.Authority.leave(policy, caller.participant_id)
    assert :ok = TestAudioOutputSink.playback_completed(sink)
    assert_receive {:DOWN, ^monitor, :process, ^room_pid, :opening_audio_unavailable}, 1_000
    assert_received {:opening_audio_telemetry, @opening_audio_stop_event, _, %{outcome: :failed}}

    refute_received {:opening_audio_telemetry, @opening_audio_stop_event, _,
                     %{outcome: :completed}}
  end

  test "plays its own opening voice with a human initial receiver and releases it after playback" do
    configure_speech_runtime()

    plan =
      compile_plan(
        receiver: :human,
        edit_source: fn source ->
          put_in(source, [:participants, "staff"], %{
            type: "human",
            connection: %{service: "web", mode: "receive", admission: "transfer"},
            capabilities: %{text_to_speech: %{provider: "morse", model: "morse"}}
          })
        end
      )

    assert plan.participants["staff"].capabilities.text_to_speech.provider == "morse"
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    receiver = Map.fetch!(plan.participants, plan.entry_receiver)
    assert receiver.kind == :human
    assert receiver.capabilities.text_to_speech == nil
    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan)
    assert_receive {:test_tts_transport_started, transport, connection}
    assert URI.decode_query(URI.parse(connection.url).query)["model"] == "flux-opening-voice"
    monitor = Process.monitor(transport)

    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    receiver_command = attach_command(plan, room, receiver, "conn-human-receiver")
    assert {:ok, _receiver_attachment} = TestTransferConnection.attach(receiver_command, nil)
    command = attach_command(plan, room, caller, "conn-human-opening")
    assert {:ok, _attachment} = TestTransferConnection.attach(command, sink)
    assert_receive {:test_tts_control, ^transport, speak}
    assert JSON.decode!(speak)["text"] == "This call may be recorded."
    assert_receive {:test_tts_control, ^transport, _flush}
    complete_speech(transport, sink, "human-opening")
    assert_eventually_open(plan)
    assert_receive {:DOWN, ^monitor, :process, ^transport, _reason}
    refute_receive {:test_agent_runtime_stream, _provider, _request}
  end

  for {source, record_entry?, receiver} <- [
        {:file_url, true, :agent},
        {:text, true, :agent},
        {:file_url, false, :agent},
        {:file_url, false, :human},
        {:text, true, :human},
        {:cached, true, :human},
        {:cached, false, :human}
      ] do
    @record_receiver receiver
    @record_entry? record_entry?
    test "records the opening announcement on the room track without attributing it to the caller during #{source} opening (record Entry #{@record_entry?}, #{@record_receiver})" do
      Vxpipe.CallEngine.RoomFormatFixture.configure_48k_room()
      configure_speech_runtime()

      configure_opening_audio(
        {:ok, %Download{body: wave(<<1, 0, 2, 0>>), content_type: "audio/wav"}}
      )

      clock = :atomics.new(1, [])
      configure_recording_clock(clock)

      opening =
        case unquote(source) do
          :file_url ->
            %{type: "file_url", url: "https://assets.example.test/notice.wav"}

          source when source in [:text, :cached] ->
            %{type: "text", text: "Notice."}
        end

      if unquote(source) == :cached, do: warm_recording_opening(opening)

      options =
        if @record_entry?,
          do: [],
          else: [entry: %{type: "entry", while_present: %{record_audio: false}}]

      plan =
        compile_plan(
          [opening_audio: opening, record_audio: true, receiver: @record_receiver] ++ options
        )

      caller = Map.fetch!(plan.participants, plan.entry_caller)

      individual_tracks =
        if @record_receiver == :human,
          do: [plan.entry_caller, plan.entry_receiver],
          else: [plan.entry_caller]

      assert {:ok, room} =
               Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan,
                 recording: [
                   enabled: true,
                   targets: [:room_track, {:individual_participants, individual_tracks}],
                   writer: {Vxpipe.CallEngine.TestRecordingWriter, [observer: self()]},
                   maximum_pull_frames: 8
                 ]
               )

      assert_receive {:test_recording_writer_opened, _caller, recording,
                      %{stream_id: "room-track"}}

      sink = start_supervised!({TestAudioOutputSink, observer: self()})

      second_sink =
        start_supervised!({TestAudioOutputSink, observer: self()}, id: :second_listener)

      if @record_receiver == :human do
        receiver = Map.fetch!(plan.participants, plan.entry_receiver)

        assert {:ok, _} =
                 TestTransferConnection.attach(
                   attach_command(plan, room, receiver, "conn-direct"),
                   second_sink
                 )
      end

      command = attach_command(plan, room, caller, "conn-opening-recording")
      assert {:ok, attachment} = TestTransferConnection.attach(command, sink)

      if unquote(source) == :text do
        assert_receive {:test_tts_transport_started, transport, _connection}
        assert_receive {:test_tts_control, ^transport, _speak}, 1_000
        assert_receive {:test_tts_control, ^transport, _flush}

        TestTextToSpeechTransport.deliver_control(
          transport,
          ~s({"type":"SpeechStarted","request_id":"req","speech_id":"recording-opening"})
        )

        TestTextToSpeechTransport.deliver_audio(transport, <<1, 0, 2, 0>>)

        TestTextToSpeechTransport.deliver_control(
          transport,
          ~s({"type":"SpeechMetadata","request_id":"req","speech_id":"recording-opening"})
        )
      end

      listener_id = caller.participant_id

      assert_receive {:test_audio_output, ^sink,
                      %{participant_id: ^listener_id, audio_scope: :private, origin: :room} =
                        opening_frame}

      assert_receive {:test_audio_output_finish, ^sink, _request}
      refute_received {:test_audio_output, ^second_sink, _frame}
      if unquote(source) == :cached, do: refute_received({:test_tts_control, _, _command})
      mixer = Vxpipe.CallEngine.RoomMixer.whereis(room.incarnation_id)

      assert :ok = TestAudioOutputSink.playback_started(sink)
      assert :ok = TestAudioOutputSink.playback_progress(sink, 20, 100)

      assert {:ok, handoff} =
               Vxpipe.CallEngine.RoomMixer.open_recording_egress(
                 mixer,
                 command.connection_id,
                 listener_id
               )

      offer_result = if @record_entry?, do: :ok, else: :ignored

      assert ^offer_result =
               Vxpipe.CallEngine.Recording.EgressHandoff.offer(
                 handoff,
                 %Vxpipe.CallEngine.Media.EgressAcceptedFrame{
                   tenant_id: plan.tenant_id,
                   room_id: plan.room_id,
                   incarnation_id: room.incarnation_id,
                   source_participant_id: opening_frame.participant_id,
                   connection_id: command.connection_id,
                   sample_rate: 48_000,
                   channels: 1,
                   origin: opening_frame.origin,
                   payload: :binary.copy(<<500::little-signed-16>>, 960)
                 }
               )

      assert :ok = CallEngine.push_room_audio(attachment, recording_frame(plan, room, caller, 0))

      # Room-origin audio is admitted to the recording even while the opening
      # gate holds live audio: the announcement lands on the room track from
      # the start, never attributed to the caller.
      expected = if @record_entry?, do: 1, else: 0
      assert {:ok, _} = Vxpipe.CallEngine.RoomMixer.flush_through(mixer, 0)
      assert %{accepted_chunks: ^expected} = Vxpipe.CallEngine.RoomRecording.stats(recording)

      if @record_entry? do
        assert_receive {:test_recording_chunk, "room-track", announcement}
        assert announcement.offset_samples == 0
        assert announcement.source_participant_ids == ["__room__"]
      end

      :atomics.put(clock, 1, 40)
      assert :ok = TestAudioOutputSink.playback_completed(sink)
      assert_eventually_open(plan)

      # Decoding may finish after the opening gate changes; its original timestamp is still held.
      assert :ok =
               CallEngine.push_room_audio(attachment, recording_frame(plan, room, caller, 960))

      assert {:ok, %{delivered: 0}} = Vxpipe.CallEngine.RoomMixer.flush_through(mixer, 960)
      assert %{accepted_chunks: ^expected} = Vxpipe.CallEngine.RoomRecording.stats(recording)

      assert :ok =
               CallEngine.push_room_audio(attachment, recording_frame(plan, room, caller, 1920))

      # The announcement is already on the room track from the gate-closed
      # phase. Offer this later room audio now that the room is open: it lands
      # on the room track at the same room-clock instant as the caller's live
      # audio, never attributed to the caller.
      assert {:ok, announcement_handoff} =
               Vxpipe.CallEngine.RoomMixer.open_recording_egress(
                 mixer,
                 "conn-opening-announcement",
                 listener_id
               )

      assert :ok =
               Vxpipe.CallEngine.Recording.EgressHandoff.offer(
                 announcement_handoff,
                 %Vxpipe.CallEngine.Media.EgressAcceptedFrame{
                   tenant_id: plan.tenant_id,
                   room_id: plan.room_id,
                   incarnation_id: room.incarnation_id,
                   source_participant_id: caller.participant_id,
                   connection_id: "conn-opening-announcement",
                   sample_rate: 48_000,
                   channels: 1,
                   origin: :room,
                   payload: :binary.copy(<<500::little-signed-16>>, 960)
                 }
               )

      assert {:ok, %{delivered: 2}} = Vxpipe.CallEngine.RoomMixer.flush_through(mixer, 1920)
      assert_receive {:test_recording_chunk, "room-track", room}
      assert room.offset_samples == 1920
      assert room.source_participant_ids == ["__room__"]
      assert_receive {:test_recording_chunk, individual_id, individual}
      assert individual_id != "room-track"
      assert individual.offset_samples == 1920
      total = expected + 2
      assert %{accepted_chunks: ^total} = Vxpipe.CallEngine.RoomRecording.stats(recording)
    end
  end

  defp warm_recording_opening(opening) do
    plan = compile_plan(opening_audio: opening)
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    assert {:ok, room} = CallEngine.TestCallStartup.start_call(plan)
    assert_receive {:test_tts_transport_started, voice, _}, 1_000
    sink = start_supervised!({TestAudioOutputSink, observer: self()}, id: :cache_warmup)

    assert {:ok, _} =
             TestTransferConnection.attach(attach_command(plan, room, caller, "warmup"), sink)

    assert_receive {:test_tts_control, ^voice, _speak}, 1_000
    assert_receive {:test_tts_control, ^voice, _flush}, 1_000
    complete_speech(voice, sink, "warmup")
    assert_eventually_open(plan)
  end

  for outcome <- [:hangup, :handoff] do
    @outcome outcome
    test "without an opening Entry waits at connect and applies #{@outcome} after an unmapped key" do
      configure_speech_runtime()
      plan = compile_plan(opening_audio: nil, entry: menu(@outcome))
      caller = Map.fetch!(plan.participants, plan.entry_caller)

      assert {:ok, room} =
               CallEngine.TestCallStartup.start_call(plan,
                 archive: [
                   enabled: true,
                   writer: {CallEngine.TestCollectingArchiveWriter, self()},
                   maximum_pending_facts: 64,
                   retry_delay_ms: 5,
                   drain_timeout_ms: 1_000
                 ]
               )

      [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
      monitor = Process.monitor(authority)
      sink = start_supervised!({TestAudioOutputSink, observer: self()})

      assert {:ok, _} =
               TestTransferConnection.attach(attach_command(plan, room, caller, "menu"), sink)

      assert {:ok, {:ignored, :no_matching_action}} = press(plan, room, caller, "9")

      case @outcome do
        :hangup ->
          assert_receive {:DOWN, ^monitor, :process, ^authority, {:shutdown, :no_key_pressed}},
                         2_500

        :handoff ->
          assert_receive {:test_archive_fact,
                          %{
                            kind: :participant_transfer_completed,
                            payload: %{"trigger" => %{"reason" => "key_wait_elapsed"}}
                          }},
                         2_500

          assert_eventually_open(plan)
      end
    end
  end

  test "a completed file opening starts the menu deadline while caller speech preparation is pending" do
    Vxpipe.CallEngine.RoomFormatFixture.configure_48k_room()
    configure_speech_runtime()

    configure_opening_audio(
      {:ok, %Download{body: wave(<<1, 0, 2, 0>>), content_type: "audio/wav"}}
    )

    plan =
      compile_plan(
        opening_audio: %{type: "file_url", url: "https://assets.example.test/menu.wav"},
        entry: menu(:hangup)
      )

    caller = Map.fetch!(plan.participants, plan.entry_caller)
    credentials = %{{plan.tenant_id, "deepgram", "default"} => %{"api_key" => "test"}}

    assert {:ok, room} =
             CallEngine.TestCallStartup.start_call_raw(plan,
               call_lifecycle: [
                 readiness_timeout_ms: 10_000,
                 timer: {TestCallLifecycleTimer, [observer: self()]}
               ],
               credential_source:
                 {CallEngine.TestTenantCredentialSource, {:await, self(), credentials}}
             )

    assert_receive {:test_call_lifecycle_timer_scheduled, {_, _, :readiness} = original_deadline,
                    10_000}

    assert_receive {:tenant_credential_resolver_waiting, _}, 1_000
    [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
    monitor = Process.monitor(authority)
    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    command = attach_command(plan, room, caller, "menu")

    connection =
      start_supervised!(
        {TestTransferConnection, command: command, output: sink, observer: self()}
      )

    attach = Task.async(fn -> GenServer.call(connection, :attach) end)
    assert_receive {:tenant_credential_resolver_waiting, attachment_preparer}, 1_000
    send(attachment_preparer, :resolve)
    assert {:ok, _} = Task.await(attach)
    assert_receive {:test_audio_output_finish, ^sink, _}, 1_000
    before_completion = :sys.get_state(authority).entry_run
    assert before_completion.timer == nil
    %{worker: player, request: request, phase: :playing} = before_completion.playback
    stale_request = %{request | correlation_id: "stale-opening"}
    send(authority, {:vxpipe_opening_audio_playback, player, stale_request, :completed})
    assert :sys.get_state(authority).entry_run.timer == nil
    refute_received {:test_call_lifecycle_timer_cancelled, ^original_deadline}

    assert :ok = TestAudioOutputSink.playback_completed(sink)
    assert_receive {:test_call_lifecycle_timer_cancelled, ^original_deadline}
    timer = :sys.get_state(authority).entry_run.timer
    assert is_reference(timer)
    send(authority, {:vxpipe_opening_audio_playback, player, request, :completed})
    :ok = TestCallLifecycleTimer.fire(original_deadline)
    assert :sys.get_state(authority).entry_run.timer == timer
    assert_receive {:DOWN, ^monitor, :process, ^authority, {:shutdown, :no_key_pressed}}, 2_000
  end

  test "Entry accepts a mapped key only after actual opening playback" do
    Vxpipe.CallEngine.RoomFormatFixture.configure_48k_room()
    configure_speech_runtime()

    configure_opening_audio(
      {:ok, %Download{body: wave(<<1, 0, 2, 0>>), content_type: "audio/wav"}}
    )

    plan =
      compile_plan(
        opening_audio: %{type: "file_url", url: "https://assets.example.test/menu.wav"},
        entry: menu(:hangup)
      )

    caller = Map.fetch!(plan.participants, plan.entry_caller)

    assert {:ok, room} =
             CallEngine.TestCallStartup.start_call(plan,
               call_lifecycle: [
                 readiness_timeout_ms: 500,
                 idle_timeout_ms: 5_000,
                 timer: {TestCallLifecycleTimer, [observer: self()]}
               ]
             )

    assert_receive {:test_call_lifecycle_timer_scheduled, readiness_timer, 500}
    [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
    {_, activation, _} = RoomAuthority.active_participant(:sys.get_state(authority))
    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    command = attach_command(plan, room, caller, "menu")
    assert {:ok, _} = TestTransferConnection.attach(command, sink)
    assert_receive {:test_audio_output_finish, ^sink, _request}, 1_000
    opening = :sys.get_state(authority).entry_run.playback
    assert {:ok, {:ignored, :opening_playing}} = press(plan, room, caller, "1")
    connection = TestTransferConnection.run(command, fn -> self() end)
    await_initial_resource_observation(authority, System.monotonic_time(:millisecond) + 1_000)
    assert :ok = GenServer.call(connection, :defer_readiness)
    assert :ok = TestAudioOutputSink.playback_completed(sink)
    assert_receive {:test_call_lifecycle_timer_cancelled, ^readiness_timer}

    assert %{status: :waiting_for_key, readiness: nil, release_task: nil} =
             :sys.get_state(authority).startup

    :ok = TestCallLifecycleTimer.fire(readiness_timer)
    mixer = CallEngine.RoomMixer.whereis(room.incarnation_id)
    assert :ok = CallEngine.RoomMixer.push(mixer, recording_frame(plan, room, caller, 96_000))
    assert %{buffered_timestamps: 0} = CallEngine.RoomMixer.stats(mixer)
    assert {:ok, {:ignored, :no_matching_action}} = press(plan, room, caller, "9")
    assert {:ok, :started} = press(plan, room, caller, "1")
    assert {:ok, {:ignored, :transfer_in_progress}} = press(plan, room, caller, "1")
    send(authority, {:entry_key_wait_elapsed, activation})
    assert_receive {:test_transfer_readiness_waiting, ^connection}, 1_000
    assert :ok = GenServer.call(connection, :complete_readiness)
    assert_eventually_open(plan)

    send(authority, {:vxpipe_opening_audio_ready, opening.gate})
    send(authority, {:vxpipe_opening_audio_playback, opening.worker, opening.request, :completed})
    send(authority, {:entry_opening_prepared, activation, make_ref(), {:error, :stale}})
    send(authority, {:DOWN, opening.gate_monitor, :process, opening.gate, :stale})

    assert {%{flow_key: "alternate"}, _, _} =
             RoomAuthority.active_participant(:sys.get_state(authority))
  end

  defp press(plan, room, caller, key),
    do:
      CallEngine.keypad_input(
        plan.tenant_id,
        plan.room_id,
        room.incarnation_id,
        caller.participant_id,
        key,
        %{source: :media_stream, event_id: unique_id("key")}
      )

  defp menu(outcome),
    do: %{
      type: "entry",
      wait_for_key_ms: 1000,
      on_no_key: Atom.to_string(outcome),
      keypad_actions: %{caller: %{"1" => %{type: "transfer", participant: "alternate"}}}
    }

  test "admits no caller input until configured text finishes actual playout" do
    attach_opening_audio_telemetry()
    configure_speech_runtime()
    plan = compile_plan()
    caller = Map.fetch!(plan.participants, plan.entry_caller)

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call(plan,
               archive: [
                 enabled: true,
                 writer: {CallEngine.TestCollectingArchiveWriter, self()},
                 maximum_pending_facts: 64,
                 retry_delay_ms: 5,
                 drain_timeout_ms: 1_000
               ]
             )

    assert_receive {:test_tts_transport_started, tts_transport, _connection}

    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    command = attach_command(plan, room, caller, "conn-opening")

    assert {:ok, attachment} = TestTransferConnection.attach(command, sink)
    assert_receive {:test_stt_transport_started, stt_transport, _connection}

    assert_receive {:test_tts_control, ^tts_transport, speak}
    assert JSON.decode!(speak) == %{"text" => "This call may be recorded.", "type" => "Speak"}
    assert_receive {:test_tts_control, ^tts_transport, _flush}, 1_000

    assert {:error, %Error{code: :opening_audio_in_progress}} =
             TestTransferConnection.send_text(
               send_command(plan, room, caller, "conn-opening", "Too early")
             )

    [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
    state = :sys.get_state(authority)
    entry = Map.fetch!(plan.participants, "__entry__")
    id = entry.participant_id
    assert {^entry, activation, pid} = RoomAuthority.active_participant(state)

    identity =
      Map.take(command, [:tenant_id, :room_id, :incarnation_id, :connection_id, :participant_id])

    recognizer = Map.fetch!(state.connections, command.connection_id).speech_to_text.capability

    onset = %CallEngine.Provider.SpeechToText.Signal{
      kind: :turn_started,
      provider_sequence: 1,
      text: "Hello"
    }

    send(authority, {:vxpipe_stt_signal, recognizer, identity, onset})
    _ = :sys.get_state(authority)
    refute_receive {:vxpipe_event, %CallEngine.Event.ParticipantTurnStarted{}}, 0

    refute MapSet.member?(
             state.participant_ids,
             plan.participants[plan.entry_receiver].participant_id
           )

    assert is_binary(activation)
    entry_supervisor = Map.fetch!(state.participant_supervisors, id)
    workers = supervised_child(entry_supervisor, CallEngine.Entry.CapabilitySupervisor)
    voice_tree = supervised_child(workers, CallEngine.Capability.TextToSpeech.Tree)
    voice = CallEngine.Capability.TextToSpeech.Tree.capability(voice_tree)
    entry_down = Process.monitor(pid)
    voice_down = Process.monitor(voice)

    assert_receive {:test_archive_fact,
                    %{kind: :participant_joined, participant_id: ^id, activation_id: ^activation}}

    assert {:ok, {:ignored, :opening_playing}} =
             CallEngine.keypad_input(
               plan.tenant_id,
               plan.room_id,
               room.incarnation_id,
               caller.participant_id,
               "1",
               %{source: :media_stream, event_id: "opening:1"}
             )

    assert_receive {:test_archive_fact,
                    %{
                      kind: :keypad_pressed,
                      participant_id: ^id,
                      activation_id: ^activation,
                      payload: %{
                        "key" => "1",
                        "pressed_by" => "caller",
                        "event_id" => "opening:1",
                        "outcome" => "ignored",
                        "reason" => "opening_playing"
                      }
                    }},
                   1_000

    assert :ok = CallEngine.push_audio(attachment, audio_frame(plan, room, caller, 1))
    refute_receive {:test_stt_audio, ^stt_transport, _audio}

    TestTextToSpeechTransport.deliver_control(
      tts_transport,
      ~s({"type":"SpeechStarted","request_id":"req","speech_id":"opening"})
    )

    TestTextToSpeechTransport.deliver_audio(tts_transport, <<1, 0, 2, 0>>)
    assert_receive {:test_audio_output, ^sink, frame}
    assert frame.audio_scope == :private

    TestTextToSpeechTransport.deliver_control(
      tts_transport,
      ~s({"type":"SpeechMetadata","request_id":"req","speech_id":"opening"})
    )

    assert_receive {:test_audio_output_finish, ^sink, _turn_id}
    assert RoomAuthority.input_admission(plan.tenant_id, plan.room_id) == :opening_audio

    assert :ok = TestAudioOutputSink.playback_started(sink)
    assert :ok = TestAudioOutputSink.playback_progress(sink, 20, 100)
    assert RoomAuthority.input_admission(plan.tenant_id, plan.room_id) == :opening_audio

    assert :ok = TestAudioOutputSink.playback_completed(sink)
    assert_eventually_open(plan)

    assert_receive {:test_archive_fact,
                    %{
                      kind: :participant_transfer_completed,
                      activation_id: ^activation,
                      payload: %{
                        "trigger" => %{"type" => "entry", "reason" => "opening_completed"}
                      }
                    }}

    assert_receive {:DOWN, ^entry_down, :process, ^pid, :shutdown}
    assert_receive {:DOWN, ^voice_down, :process, _, _}

    assert_receive {:test_archive_fact,
                    %{kind: :participant_left, participant_id: ^id, activation_id: ^activation}}

    assert {%{kind: :agent}, _, _} = RoomAuthority.active_participant(:sys.get_state(authority))

    assert_receive {:opening_audio_telemetry, @opening_audio_stop_event,
                    %{count: 1, duration: duration}, %{outcome: :completed, source: :text}}

    assert duration >= 0

    assert :ok = CallEngine.push_audio(attachment, audio_frame(plan, room, caller, 2))
    assert_receive {:test_stt_audio, ^stt_transport, <<2>>}

    assert :ok =
             TestTransferConnection.send_text(
               send_command(plan, room, caller, "conn-opening", "Now ready")
             )
  end

  test "losing the voice preparation worker tears down the unfinished Entry activation" do
    configure_speech_runtime()
    plan = compile_plan()
    credentials = %{{plan.tenant_id, "deepgram", "default"} => %{"api_key" => "test"}}

    assert {:ok, _room} =
             CallEngine.TestCallStartup.start_call_raw(plan,
               credential_source:
                 {CallEngine.TestTenantCredentialSource, {:await, self(), credentials}}
             )

    assert_receive {:tenant_credential_resolver_waiting, _}, 1_000
    [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
    {_, activation, run} = :sys.get_state(authority).entry_run.binding
    workers = CallEngine.Entry.CapabilitySupervisor.whereis(activation)
    preparer = supervised_child(workers, Task)
    room_down = Process.monitor(authority)
    entry_down = Process.monitor(run)
    Process.exit(preparer, :kill)
    assert_receive {:DOWN, ^room_down, :process, ^authority, :opening_audio_unavailable}, 1_000
    assert_receive {:DOWN, ^entry_down, :process, ^run, _}, 1_000
    refute_received {:test_call_ready, _}
  end

  test "ends the room when required opening speech fails" do
    attach_opening_audio_telemetry()
    configure_speech_runtime()
    plan = compile_plan()
    caller = Map.fetch!(plan.participants, plan.entry_caller)

    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan)
    assert_receive {:test_tts_transport_started, tts_transport, _connection}

    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    command = attach_command(plan, room, caller, "conn-opening-failure")

    assert {:ok, _attachment} = TestTransferConnection.attach(command, sink)
    assert_receive {:test_tts_control, ^tts_transport, _speak}, 1_000
    assert_receive {:test_tts_control, ^tts_transport, _flush}, 1_000

    [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
    room_monitor = Process.monitor(authority)

    [{lifecycle, _}] =
      Registry.lookup(CallEngine.RoomRegistry, {:call_lifecycle, room.incarnation_id})

    TestTextToSpeechTransport.deliver_control(
      tts_transport,
      ~s({"type":"Error","request_id":"req","code":"MESSAGE_INVALID"})
    )

    assert_receive {:DOWN, ^room_monitor, :process, ^authority, :opening_audio_unavailable},
                   1_000

    assert_receive {:opening_audio_telemetry, @opening_audio_stop_event,
                    %{count: 1, duration: duration}, %{outcome: :failed, source: :text}}

    assert duration >= 0

    assert_receive {:opening_audio_telemetry, @startup_stop, _,
                    %{outcome: :failed, blockers: blockers, emitter: ^lifecycle}}

    assert :opening_audio in blockers
    refute_receive {:opening_audio_telemetry, @startup_stop, _, %{emitter: ^lifecycle}}
  end

  test "targets the entry caller rather than another attached participant" do
    configure_speech_runtime()
    plan = compile_plan(receiver: :human)
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    receiver = Map.fetch!(plan.participants, plan.entry_receiver)

    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call(plan)
    assert_receive {:test_tts_transport_started, tts_transport, _connection}

    receiver_sink =
      start_supervised!({TestAudioOutputSink, observer: self()}, id: :receiver_opening_sink)

    receiver_command =
      attach_command(plan, room, receiver, "conn-opening-receiver")

    assert {:ok, _attachment} = TestTransferConnection.attach(receiver_command, receiver_sink)
    refute_receive {:test_tts_control, ^tts_transport, _payload}
    refute_receive {:test_audio_output, ^receiver_sink, _frame}
    assert RoomAuthority.input_admission(plan.tenant_id, plan.room_id) == :opening_audio

    caller_sink =
      start_supervised!({TestAudioOutputSink, observer: self()}, id: :caller_opening_sink)

    caller_command = attach_command(plan, room, caller, "conn-opening-caller")
    assert {:ok, _attachment} = TestTransferConnection.attach(caller_command, caller_sink)
    assert_receive {:test_tts_control, ^tts_transport, _speak}, 1_000
    assert_receive {:test_tts_control, ^tts_transport, _flush}, 1_000

    complete_speech(tts_transport, caller_sink, "opening-caller-only")
    refute_receive {:test_audio_output, ^receiver_sink, _frame}
    assert_eventually_open(plan)
  end

  test "reuses bounded rendered text for the same tenant and text-to-speech identity" do
    Vxpipe.CallEngine.RoomFormatFixture.configure_48k_room()
    configure_speech_runtime()
    configure_opening_audio({:error, :unexpected_file_fetch})

    archive = [
      enabled: true,
      writer: {CallEngine.TestCollectingArchiveWriter, self()},
      maximum_pending_facts: 64,
      retry_delay_ms: 5,
      drain_timeout_ms: 1_000
    ]

    first_plan = compile_plan()
    first_caller = Map.fetch!(first_plan.participants, first_plan.entry_caller)

    assert {:ok, first_room} =
             Vxpipe.CallEngine.TestCallStartup.start_call_raw(first_plan, archive: archive)

    assert_receive {:test_tts_transport_started, first_tts, _connection}

    first_sink =
      start_supervised!({TestAudioOutputSink, observer: self()}, id: :first_text_cache_sink)

    first_command = attach_command(first_plan, first_room, first_caller, "conn-text-cache-first")
    assert {:ok, _attachment} = TestTransferConnection.attach(first_command, first_sink)
    assert_receive {:test_tts_control, ^first_tts, _speak}
    assert_receive {:test_tts_control, ^first_tts, _flush}
    complete_speech(first_tts, first_sink, "text-cache-first")
    assert_eventually_open(first_plan)
    first_entry = Map.fetch!(first_plan.participants, "__entry__").participant_id

    assert_receive {:test_archive_fact,
                    %{
                      kind: :usage_observed,
                      participant_id: ^first_entry,
                      payload: %{"capability" => "text_to_speech"}
                    }},
                   1_000

    second_plan = compile_plan()
    second_caller = Map.fetch!(second_plan.participants, second_plan.entry_caller)

    assert {:ok, second_room} =
             Vxpipe.CallEngine.TestCallStartup.start_call_raw(second_plan, archive: archive)

    assert_receive {:test_tts_transport_started, second_tts, _connection}

    second_sink =
      start_supervised!({TestAudioOutputSink, observer: self()}, id: :second_text_cache_sink)

    second_command =
      attach_command(second_plan, second_room, second_caller, "conn-text-cache-second")

    assert {:ok, _attachment} = TestTransferConnection.attach(second_command, second_sink)
    assert_receive {:test_audio_output, ^second_sink, frame}
    assert frame.payload == <<1, 0, 2, 0>>
    assert frame.audio_scope == :private
    assert_receive {:test_audio_output_finish, ^second_sink, _correlation_id}
    refute_receive {:test_tts_control, ^second_tts, _payload}

    assert :ok = TestAudioOutputSink.playback_started(second_sink)
    assert :ok = TestAudioOutputSink.playback_completed(second_sink)
    assert_eventually_open(second_plan)
    second_entry = Map.fetch!(second_plan.participants, "__entry__").participant_id

    refute_receive {:test_archive_fact,
                    %{
                      kind: :usage_observed,
                      participant_id: ^second_entry,
                      payload: %{"capability" => "text_to_speech"}
                    }},
                   100

    third_plan = compile_plan(opening_credential_name: "another-opening-binding")
    third_caller = Map.fetch!(third_plan.participants, third_plan.entry_caller)

    assert {:ok, third_room} =
             Vxpipe.CallEngine.TestCallStartup.start_call_raw(third_plan, archive: archive)

    assert_receive {:test_tts_transport_started, third_tts, _connection}

    third_sink =
      start_supervised!({TestAudioOutputSink, observer: self()}, id: :third_text_cache_sink)

    third_command = attach_command(third_plan, third_room, third_caller, "conn-text-cache-third")
    assert {:ok, _attachment} = TestTransferConnection.attach(third_command, third_sink)
    assert_receive {:test_tts_control, ^third_tts, _speak}
    assert_receive {:test_tts_control, ^third_tts, _flush}
    complete_speech(third_tts, third_sink, "text-cache-third")
    assert_eventually_open(third_plan)
    third_entry = Map.fetch!(third_plan.participants, "__entry__").participant_id

    assert_receive {:test_archive_fact,
                    %{
                      kind: :usage_observed,
                      participant_id: ^third_entry,
                      payload: %{"capability" => "text_to_speech"}
                    }},
                   1_000

    config = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    Application.put_env(
      :vxpipe_call_engine,
      Vxpipe.CallEngine.Application,
      Keyword.update!(
        config,
        :room_mixer,
        &Keyword.merge(&1, sample_rate: 16_000, frame_samples: 320)
      )
    )

    fourth_plan = compile_plan()
    fourth_caller = Map.fetch!(fourth_plan.participants, fourth_plan.entry_caller)
    assert {:ok, fourth_room} = Vxpipe.CallEngine.TestCallStartup.start_call_raw(fourth_plan)
    assert_receive {:test_tts_transport_started, fourth_tts, _connection}

    fourth_sink =
      start_supervised!({TestAudioOutputSink, observer: self()}, id: :fourth_text_cache_sink)

    fourth_command =
      attach_command(fourth_plan, fourth_room, fourth_caller, "conn-text-cache-fourth")

    assert {:ok, _attachment} = TestTransferConnection.attach(fourth_command, fourth_sink)
    assert_receive {:test_tts_control, ^fourth_tts, _speak}
    assert_receive {:test_tts_control, ^fourth_tts, _flush}
    complete_speech(fourth_tts, fourth_sink, "text-cache-fourth")
    assert_eventually_open(fourth_plan)
  end

  test "starts caller-idle timing only after opening playout completes" do
    configure_speech_runtime()
    plan = compile_plan()
    caller = Map.fetch!(plan.participants, plan.entry_caller)

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan,
               call_lifecycle: [
                 readiness_timeout_ms: 30_000,
                 idle_timeout_ms: 15_000,
                 timer: {TestCallLifecycleTimer, [observer: self()]}
               ]
             )

    assert_receive {:test_call_lifecycle_timer_scheduled, _maximum_timer, 60_000}
    assert_receive {:test_call_lifecycle_timer_scheduled, readiness_timer, 30_000}
    assert_receive {:test_tts_transport_started, tts_transport, _connection}

    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    command = attach_command(plan, room, caller, "conn-opening-idle")
    assert {:ok, _attachment} = TestTransferConnection.attach(command, sink)
    assert_receive {:test_stt_transport_started, _stt_transport, _connection}
    refute_receive {:test_call_lifecycle_timer_cancelled, ^readiness_timer}
    assert_receive {:test_tts_control, ^tts_transport, _speak}, 1_000
    assert_receive {:test_tts_control, ^tts_transport, _flush}, 1_000
    refute_receive {:test_call_lifecycle_timer_scheduled, _idle_timer, 15_000}

    complete_speech(tts_transport, sink, "opening-idle")
    assert_eventually_open(plan)
    assert_receive {:test_call_lifecycle_timer_cancelled, ^readiness_timer}
    assert_receive {:test_call_lifecycle_timer_scheduled, _idle_timer, 15_000}
  end

  test "starting a pre-admitted plan preserves its prepared 16 kHz audio format" do
    Vxpipe.CallEngine.RoomFormatFixture.configure_48k_room()
    configure_speech_runtime()
    format = %{sample_rate: 16_000, frame_samples: 320, channels: 1}
    assert {:ok, plan} = CallEngine.prepare_call_audio(compile_plan(), room_format: format)
    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan)
    mixer = Vxpipe.CallEngine.RoomMixer.whereis(room.incarnation_id)
    assert {:ok, config} = Vxpipe.CallEngine.RoomMixer.ingress_configuration(mixer)
    assert Map.take(config, Map.keys(format)) == format
  end

  test "a historical 48 kHz prepared plan retains its clock after a default change" do
    Vxpipe.CallEngine.RoomFormatFixture.configure_48k_room()
    configure_speech_runtime()
    assert {:ok, plan} = CallEngine.prepare_call_audio(compile_plan())
    legacy_plan = %{plan | wait_sound_assets: Map.delete(plan.wait_sound_assets, :room_format)}
    app = Vxpipe.CallEngine.Application
    config = Application.fetch_env!(:vxpipe_call_engine, app)

    Application.put_env(
      :vxpipe_call_engine,
      app,
      Keyword.update!(
        config,
        :room_mixer,
        &Keyword.merge(&1, sample_rate: 16_000, frame_samples: 320)
      )
    )

    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call_raw(legacy_plan)
    mixer = Vxpipe.CallEngine.RoomMixer.whereis(room.incarnation_id)

    assert {:ok, %{sample_rate: 48_000, frame_samples: 960}} =
             Vxpipe.CallEngine.RoomMixer.ingress_configuration(mixer)
  end

  test "a file opening uses the running room rate after the application default changes" do
    configure_speech_runtime()
    pcm = :binary.copy(<<1000::little-signed-16>>, 96)
    configure_opening_audio({:ok, %Download{body: wave(pcm), content_type: "audio/wav"}})
    config = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    Application.put_env(
      :vxpipe_call_engine,
      Vxpipe.CallEngine.Application,
      Keyword.update!(
        config,
        :room_mixer,
        &Keyword.merge(&1, sample_rate: 16_000, frame_samples: 320)
      )
    )

    plan =
      compile_plan(
        opening_audio: %{type: "file_url", url: "https://assets.example.test/rate.wav"},
        receiver: :human
      )

    caller = Map.fetch!(plan.participants, plan.entry_caller)
    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan)
    Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, config)
    receiver = Map.fetch!(plan.participants, plan.entry_receiver)

    assert {:ok, _} =
             TestTransferConnection.attach(
               attach_command(plan, room, receiver, "file-receiver"),
               nil
             )

    sink = start_supervised!({TestAudioOutputSink, observer: self()})

    assert {:ok, _} =
             TestTransferConnection.attach(
               attach_command(plan, room, caller, "conn-file-rate"),
               sink
             )

    assert_receive {:test_audio_output, ^sink, frame}, 1000
    assert {frame.sample_rate, byte_size(frame.payload)} == {16_000, 64}
    assert_receive {:test_audio_output_finish, ^sink, _}
    assert :ok = TestAudioOutputSink.playback_completed(sink)
    assert_eventually_open(plan)
  end

  test "explicit none skips Entry for a human receiver despite a saved voice" do
    configure_speech_runtime()

    plan =
      compile_plan(
        receiver: :human,
        opening_audio: %{type: "none"},
        edit_source: &unused_entry_voice/1
      )

    assert plan.participants["__entry__"].capabilities.text_to_speech == nil
    assert {:ok, room} = CallEngine.TestCallStartup.start_call(plan)
    [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, room.room_id})
    assert :sys.get_state(authority).entry_run == nil
    refute_receive {:test_tts_transport_started, _, _}
  end

  defp unused_entry_voice(source) do
    override = %{
      source.defaults.capabilities.text_to_speech
      | credential_name: "unused-entry-voice"
    }

    source
    |> update_in([:defaults, :capabilities], &Map.delete(&1, :text_to_speech))
    |> put_in([:participants, "__entry__", :capabilities], %{text_to_speech: override})
  end

  test "a native receptionist starts after the caller hears Entry's spoken opening" do
    configure_speech_runtime()

    plan =
      compile_plan(
        edit_source: fn source ->
          source
          |> put_in([:defaults, :model_type], "speech_to_speech")
          |> put_in([:participants, "receiver", :capabilities], %{
            speech_to_speech: %{provider: "morse", model: "morse"}
          })
          |> put_in([:participants, "receiver", :first_message], %{
            mode: "fixed_text",
            text: "HELLO"
          })
        end
      )

    speech =
      CallEngine.TestCallStartup.speech_runtime()
      |> Keyword.put(:speech_to_speech,
        providers: %{Vxpipe.Providers.MorseCode.STSSession => [enabled: true]}
      )

    assert {:ok, room} = CallEngine.TestCallStartup.start_call_raw(plan, speech_runtime: speech)
    assert_receive {:test_tts_transport_started, transport, _}, 1_000
    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    assert {:ok, _} = CallEngine.TestCallStartup.attach_caller(plan, room, sink)
    assert_receive {:test_tts_control, ^transport, speak}, 1_000
    assert JSON.decode!(speak)["text"] == "This call may be recorded."
    refute_received {:vxpipe_event, %TextOutput{text: "HELLO"}}
    complete_speech(transport, sink, "entry-before-native")
    assert_eventually_open(plan)
    assert_receive {:test_audio_output, ^sink, %{audio_scope: :conversation} = first}, 2_000
    pcm_bytes = greeting_bytes(sink, first.correlation_id, byte_size(first.payload))
    played_ms = div(pcm_bytes * 1_000, first.sample_rate * first.channels * 2)
    assert :ok = TestAudioOutputSink.settle_playback(sink, first.correlation_id, played_ms)
    receiver_id = plan.participants[plan.entry_receiver].participant_id

    assert_receive {:vxpipe_event, %TextOutput{text: "HELLO", participant_id: ^receiver_id}},
                   2_000
  end

  defp greeting_bytes(sink, turn, bytes) do
    receive do
      {:test_audio_output, ^sink, %{correlation_id: ^turn, payload: pcm}} ->
        greeting_bytes(sink, turn, bytes + byte_size(pcm))

      {:test_audio_output_finish, ^sink, ^turn} ->
        bytes
    after
      2_000 -> flunk("The native receptionist did not finish its greeting")
    end
  end

  test "plays a file opening through a supervised room worker without text-to-speech" do
    Vxpipe.CallEngine.RoomFormatFixture.configure_48k_room()
    configure_speech_runtime()

    configure_opening_audio(
      {:ok, %Download{body: wave(<<1, 0, 2, 0>>), content_type: "audio/wav"}}
    )

    url = "https://assets.example.test/opening.wav"

    plan =
      compile_plan(
        opening_audio: %{type: "file_url", url: url},
        receiver: :human,
        edit_source: &unused_entry_voice/1
      )

    assert plan.participants["__entry__"].capabilities.text_to_speech == nil
    caller = Map.fetch!(plan.participants, plan.entry_caller)

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan,
               recording: [
                 enabled: false,
                 writer: {CallEngine.TestRecordingWriter, [observer: self()]}
               ]
             )

    refute_receive {:test_tts_transport_started, _transport, _connection}

    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    command = attach_command(plan, room, caller, "conn-file-opening")

    assert {:ok, attachment} = TestTransferConnection.attach(command, sink)
    assert_receive {:test_stt_transport_started, stt_transport, _connection}
    receiver = Map.fetch!(plan.participants, plan.entry_receiver)

    assert {:ok, _} =
             TestTransferConnection.attach(
               attach_command(plan, room, receiver, "file-receiver"),
               nil
             )

    assert_receive {:test_opening_audio_fetch, ^url, _limits}

    assert_receive {:test_audio_output, ^sink, frame}
    assert frame.participant_id == caller.participant_id
    assert frame.connection_id == "conn-file-opening"
    assert frame.payload == <<1, 0, 2, 0>>
    assert frame.audio_scope == :private
    assert_receive {:test_audio_output_finish, ^sink, correlation_id}

    assert RoomAuthority.input_admission(plan.tenant_id, plan.room_id) == :opening_audio

    assert :ok =
             CallEngine.push_audio(
               attachment,
               audio_frame(plan, room, caller, 1, "conn-file-opening")
             )

    refute_receive {:test_stt_audio, ^stt_transport, _audio}

    assert :ok = TestAudioOutputSink.playback_started(sink)
    assert :ok = TestAudioOutputSink.playback_progress(sink, 20, 100)
    assert RoomAuthority.input_admission(plan.tenant_id, plan.room_id) == :opening_audio
    assert :ok = TestAudioOutputSink.playback_completed(sink)
    assert_eventually_open(plan)

    assert is_binary(correlation_id)

    assert :ok =
             CallEngine.push_audio(
               attachment,
               audio_frame(plan, room, caller, 2, "conn-file-opening")
             )

    assert_receive {:test_stt_audio, ^stt_transport, <<2>>}
    refute_received {:test_recording_writer_opened, _, _, _}
    refute_received {:test_recording_chunk, _, _}
  end

  for outcome <- [:completed, :release_failed, :deadline] do
    @tag entry_outcome: outcome
    test "without an opening the caller remains gated until Entry handoff is #{outcome}", %{
      entry_outcome: outcome
    } do
      configure_speech_runtime()
      configure_agent_runtime_provider(Vxpipe.CallEngine.TestSelectiveAgentRuntimeModelProvider)
      plan = compile_plan(opening_audio: nil, model: "test:blocked")
      caller = Map.fetch!(plan.participants, plan.entry_caller)
      assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan)
      [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
      monitor = Process.monitor(authority)
      sink = start_supervised!({TestAudioOutputSink, observer: self()})
      command = attach_command(plan, room, caller, "no-opening")
      assert {:ok, attachment} = TestTransferConnection.attach(command, sink)
      assert_receive {:test_stt_transport_started, stt, _}, 1_000
      assert_receive {:test_agent_runtime_model_preparing, preparer}, 1_000
      state = :sys.get_state(authority)
      {entry, activation, _} = RoomAuthority.active_participant(state)
      request = state.pending_participant_transfer.request
      assert entry.kind == :entry
      assert request.source_activation_id == activation
      assert request.request_origin == :entry

      assert :ok =
               CallEngine.push_audio(attachment, audio_frame(plan, room, caller, 1, "no-opening"))

      refute_receive {:test_stt_audio, ^stt, _}, 50

      if outcome == :deadline do
        send(
          authority,
          {:vxpipe_participant_transfer_deadline, state.pending_participant_transfer.task.ref}
        )
      else
        assert :ok = GenServer.call(sink, {:defer_release, true})
        send(preparer, :release_test_agent_runtime_model)
        assert_receive {:test_audio_output_released, ^sink}, 1_000
        result = if outcome == :completed, do: :ok, else: {:error, :sink_unavailable}
        assert :ok = GenServer.call(sink, {:complete_release, result})
      end

      if outcome == :completed do
        assert_eventually_open(plan)

        assert {%{kind: :agent}, _, _} =
                 RoomAuthority.active_participant(:sys.get_state(authority))

        assert :ok =
                 CallEngine.push_audio(
                   attachment,
                   audio_frame(plan, room, caller, 2, "no-opening")
                 )

        assert_receive {:test_stt_audio, ^stt, <<2>>}
      else
        assert_receive {:DOWN, ^monitor, :process, ^authority,
                        {:shutdown, {:startup_failure, :entry_start_failed}}},
                       2_000
      end
    end
  end

  test "fails startup when required conversational speech fails after a file opening" do
    configure_speech_runtime()
    test = self()

    configure_opening_audio(fn ->
      send(test, {:test_opening_audio_waiting, self()})

      receive do
        :release_opening_audio ->
          {:ok, %Download{body: wave(<<1, 0, 2, 0>>), content_type: "audio/wav"}}
      end
    end)

    plan =
      compile_plan(
        agent_text_to_speech: true,
        opening_audio: %{
          type: "file_url",
          url: "https://assets.example.test/opening-with-tts.wav"
        }
      )

    caller = Map.fetch!(plan.participants, plan.entry_caller)

    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan)
    refute_received {:test_tts_transport_started, _, _}

    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    command = attach_command(plan, room, caller, "conn-file-opening-tts-failure")
    assert {:ok, _attachment} = TestTransferConnection.attach(command, sink)
    [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
    room_monitor = Process.monitor(authority)
    assert_receive {:test_opening_audio_waiting, worker}

    send(worker, :release_opening_audio)
    assert_receive {:test_audio_output_finish, ^sink, _}, 1_000
    assert :ok = TestAudioOutputSink.playback_completed(sink)
    assert_receive {:test_tts_transport_started, tts_transport, _}, 1_000

    TestTextToSpeechTransport.deliver_control(
      tts_transport,
      ~s({"type":"Error","request_id":"req","code":"MESSAGE_INVALID"})
    )

    assert_receive {:DOWN, ^room_monitor, :process, _authority,
                    {:shutdown, {:startup_failure, :entry_start_failed}}},
                   1_000

    refute_receive {:test_call_ready, _room_id}
  end

  test "ends the room when a required file opening cannot be loaded" do
    configure_speech_runtime()
    test = self()

    configure_opening_audio(fn ->
      send(test, {:test_opening_audio_waiting, self()})

      receive do
        :fail_opening_audio -> {:error, :unavailable}
      end
    end)

    plan =
      compile_plan(
        opening_audio: %{
          type: "file_url",
          url: "https://assets.example.test/missing.wav"
        },
        receiver: :human
      )

    caller = Map.fetch!(plan.participants, plan.entry_caller)

    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan)
    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    command = attach_command(plan, room, caller, "conn-file-opening-failure")
    assert {:ok, _attachment} = TestTransferConnection.attach(command, sink)
    [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
    room_monitor = Process.monitor(authority)
    assert_receive {:test_opening_audio_waiting, worker}
    send(worker, :fail_opening_audio)

    assert_receive {:DOWN, ^room_monitor, :process, ^authority, :opening_audio_unavailable},
                   1_000
  end

  test "startup rejects a malformed decoded opening before allocating the room" do
    plan = compile_plan(receiver: :human)
    entry = plan.participants["__entry__"]
    invalid_plan = put_in(plan.participants["__entry__"], %{entry | opening: %{type: :file_url}})

    assert {:error, %Error{code: :unsupported_call_plan, details: %{"path" => path}}} =
             CallEngine.PlanStartup.validate(invalid_plan, [])

    assert path == ["participants", "__entry__", "opening"]
  end

  test "validates a malformed planned Entry voice even when there is no opening" do
    plan = compile_plan(opening_audio: nil, receiver: :human)
    entry = Map.fetch!(plan.participants, "__entry__")
    path = ["participants", "__entry__", "capabilities", "text_to_speech"]

    entry = %{
      entry
      | capabilities: %{entry.capabilities | text_to_speech: "invalid"},
        opening_voice_path: path
    }

    invalid_plan = put_in(plan.participants["__entry__"], entry)

    assert {:error, %Error{code: :unsupported_call_plan, details: %{"path" => ^path}}} =
             CallEngine.PlanStartup.validate(invalid_plan, [])
  end

  test "a disabled file playback policy reports the authored Entry opening" do
    plan =
      compile_plan(opening_audio: %{type: "file_url", url: "https://assets.example.org/menu.wav"})

    assert {:error, %Error{code: :unsupported_call_plan, details: %{"path" => path}}} =
             CallEngine.PlanStartup.opening_runtime(plan, [])

    assert path == ["participants", "__entry__", "opening"]
  end

  test "rejects a missing resolved opening voice without falling back to the agent" do
    configure_speech_runtime()
    plan = compile_plan(agent_text_to_speech: true)

    entry = plan.participants["__entry__"]

    no_tts_plan =
      put_in(plan.participants["__entry__"], %{
        entry
        | capabilities: %{entry.capabilities | text_to_speech: nil}
      })

    path = ["defaults", "capabilities", "text_to_speech"]

    for result <- [
          Vxpipe.CallEngine.TestCallStartup.start_call_raw(no_tts_plan),
          Vxpipe.CallEngine.PlanStartup.opening_runtime(no_tts_plan, [])
        ] do
      assert {:error, %Error{code: :unsupported_call_plan, details: %{"path" => ^path}}} =
               result
    end

    assert Registry.lookup(Vxpipe.CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id}) == []
  end

  for opening_mode <- ["fixed", "generated"],
      generation <- [:pending, :complete],
      input <- [:audio, :text] do
    @protected_opening_mode opening_mode
    @protected_generation generation
    @protected_caller_input input
    test "#{opening_mode} greeting plays fully before collected caller #{input} with #{generation} generation is processed" do
      configure_speech_runtime()
      configure_agent_runtime_provider()

      opening =
        if @protected_opening_mode == "fixed",
          do: %{mode: "fixed", text: "Welcome."},
          else: %{mode: "generated"}

      plan = compile_plan(opening_audio: nil, agent_text_to_speech: true, first_message: opening)
      caller = Map.fetch!(plan.participants, plan.entry_caller)
      assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan)
      sink = start_supervised!({TestAudioOutputSink, observer: self()})
      connection_id = "protected-opening"

      assert {:ok, _} =
               TestTransferConnection.attach(
                 attach_command(plan, room, caller, connection_id),
                 sink
               )

      assert_receive {:test_tts_transport_started, voice, _}, 1_000
      assert_receive {:test_stt_transport_started, stt, _}

      assert_eventually_open(plan)

      if @protected_opening_mode == "generated" do
        assert_receive {:test_agent_runtime_stream, model, _}
        assert {:ok, response} = ModelResponse.new(text: TestDialogue.speaker("Welcome."))
        send(model, {:test_agent_runtime_response, {:ok, response}})
      end

      assert_receive {:test_tts_control, ^voice, speak}
      assert JSON.decode!(speak)["type"] == "Speak"
      assert_receive {:test_tts_control, ^voice, _flush}

      TestTextToSpeechTransport.deliver_control(
        voice,
        JSON.encode!(%{type: "SpeechStarted", speech_id: "protected"})
      )

      TestTextToSpeechTransport.deliver_audio(voice, :binary.copy(<<1, 0>>, 960))

      assert_receive {:test_audio_output, ^sink,
                      %{audio_scope: :conversation, correlation_id: greeting}}

      if @protected_generation == :complete do
        TestTextToSpeechTransport.deliver_control(
          voice,
          JSON.encode!(%{type: "SpeechMetadata", speech_id: "protected"})
        )

        assert_receive {:test_audio_output_finish, ^sink, ^greeting}
      end

      if @protected_caller_input == :text do
        assert :ok =
                 TestTransferConnection.send_text(
                   send_command(plan, room, caller, connection_id, "Please help me.")
                 )
      else
        for {event, sequence} <- [{"StartOfTurn", 1}, {"EndOfTurn", 2}] do
          TestSpeechToTextTransport.deliver(
            stt,
            JSON.encode!(%{
              type: "TurnInfo",
              request_id: "protected-caller",
              sequence_id: sequence,
              event: event,
              turn_index: 1,
              audio_window_start: 0.0,
              audio_window_end: 1.0,
              transcript: "Please help me.",
              words: [],
              end_of_turn_confidence: 0.99,
              trigger: if(event == "EndOfTurn", do: "model")
            })
          )
        end
      end

      assert_receive {:vxpipe_event, %CallEngine.Event.ParticipantTurnCompleted{}}, 1_000
      refute_received {:vxpipe_event, %CallEngine.Event.AgentTurnInterrupted{}}
      refute_receive {:test_agent_runtime_stream, _, _}, 50

      if @protected_generation == :pending do
        TestTextToSpeechTransport.deliver_control(
          voice,
          JSON.encode!(%{type: "SpeechMetadata", speech_id: "protected"})
        )

        assert_receive {:test_audio_output_finish, ^sink, ^greeting}
      end

      assert :ok = TestAudioOutputSink.playback_started(sink)
      assert :ok = TestAudioOutputSink.playback_completed(sink)
      assert_receive {:vxpipe_event, %AgentTurnCompleted{}}, 1_000
      assert_receive {:test_agent_runtime_stream, model, request}, 1_000

      assert Enum.any?(
               request.messages,
               &(&1.role == :user and JSON.decode!(&1.content)["message"] == "Please help me.")
             )

      assert Enum.any?(
               request.messages,
               &(&1.role == :assistant and JSON.decode!(&1.content)["message"] == "Welcome.")
             )

      assert {:ok, response} = ModelResponse.new(text: TestDialogue.speaker("I can help."))
      send(model, {:test_agent_runtime_response, {:ok, response}})
    end
  end

  test "emits one fixed greeting after opening playout and retains it as assistant history" do
    configure_speech_runtime()
    configure_agent_runtime_provider()

    plan =
      compile_plan(agent_text_to_speech: true, first_message: %{mode: "fixed", text: "Welcome."})

    caller = Map.fetch!(plan.participants, plan.entry_caller)

    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan)

    assert_receive {:test_tts_transport_started, tts_transport, _}

    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    command = attach_command(plan, room, caller, "conn-fixed-greeting")
    assert {:ok, _attachment} = TestTransferConnection.attach(command, sink)
    assert_receive {:test_stt_transport_started, _stt_transport, _connection}

    assert_receive {:test_tts_control, ^tts_transport, opening_speak}

    assert JSON.decode!(opening_speak) == %{
             "text" => "This call may be recorded.",
             "type" => "Speak"
           }

    assert_receive {:test_tts_control, ^tts_transport, _opening_flush}
    refute_receive {:vxpipe_event, %TextOutput{text: "Welcome."}}

    complete_speech(tts_transport, sink, "opening-fixed")
    assert_receive {:test_tts_transport_started, agent_tts, _}, 1_000
    assert_eventually_open(plan)

    assert_receive {:vxpipe_event, %TextOutput{text: "Welcome."}}
    assert_receive {:test_tts_control, ^agent_tts, greeting_speak}
    assert JSON.decode!(greeting_speak) == %{"text" => "Welcome.", "type" => "Speak"}
    assert_receive {:test_tts_control, ^agent_tts, _greeting_flush}
    complete_speech(agent_tts, sink, "fixed-greeting", :conversation)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{}}

    assert :ok =
             TestTransferConnection.send_text(
               send_command(plan, room, caller, "conn-fixed-greeting", "Hello")
             )

    assert_receive {:test_agent_runtime_stream, provider, request}

    agent = Map.fetch!(plan.participants, plan.entry_receiver)

    {:ok, instructions} =
      Vxpipe.AgentRuntime.Protocol.instructions(plan.agent_protocol, agent.prompt, :llm)

    expected =
      instructions <>
        "\n\nCurrent agent participant_id: " <> JSON.encode!(agent.participant_id) <> "."

    assert Enum.map(request.messages, &{&1.role, &1.content}) == [
             {:system, expected},
             {:assistant,
              JSON.encode!(%{
                "type" => "participant_message",
                "participant_id" =>
                  Map.fetch!(plan.participants, plan.entry_receiver).participant_id,
                "message" => "Welcome.",
                "agent_mode" => "speaker"
              })},
             {:user,
              JSON.encode!(%{
                "type" => "participant_message",
                "participant_id" => caller.participant_id,
                "agent_mode" => "listener",
                "message" => "Hello"
              })}
           ]

    assert {:ok, response} = ModelResponse.new(text: TestDialogue.speaker("Hello back."))
    send(provider, {:test_agent_runtime_response, {:ok, response}})
  end

  for played_ms <- [0, 20] do
    @greeting_played_ms played_ms
    test "fixed greeting with #{@greeting_played_ms}ms before detachment retains no unsupported speech" do
      configure_speech_runtime()
      configure_agent_runtime_provider()

      plan =
        compile_plan(
          opening_audio: nil,
          agent_text_to_speech: true,
          first_message: %{mode: "fixed", text: "Welcome to our service."}
        )

      caller = Map.fetch!(plan.participants, plan.entry_caller)
      {:ok, room} = CallEngine.TestCallStartup.start_call_raw(plan)
      sink = start_supervised!({TestAudioOutputSink, observer: self()})
      attached = attach_command(plan, room, caller, "greeting-detach")
      assert {:ok, _} = TestTransferConnection.attach(attached, sink)
      assert_receive {:test_tts_transport_started, voice, _}, 1_000
      assert_eventually_open(plan)
      assert_receive {:test_tts_control, ^voice, speak}
      assert JSON.decode!(speak)["text"] == "Welcome to our service."
      assert_receive {:test_tts_control, ^voice, _flush}
      refute_receive {:test_agent_runtime_stream, _, _}, 0

      if @greeting_played_ms > 0 do
        TestTextToSpeechTransport.deliver_control(
          voice,
          JSON.encode!(%{type: "SpeechStarted", speech_id: "partial-greeting"})
        )

        TestTextToSpeechTransport.deliver_audio(voice, :binary.copy(<<1, 0>>, 960))
        assert_receive {:test_audio_output, ^sink, %{audio_scope: :conversation}}
        assert :ok = TestAudioOutputSink.playback_started(sink)
        assert :ok = TestAudioOutputSink.playback_progress(sink, @greeting_played_ms, 100)

        assert_receive {:vxpipe_event,
                        %CallEngine.Event.AgentSpeechProgressed{played_ms: @greeting_played_ms}}
      end

      [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})

      assert :ok =
               TestTransferConnection.run(attached, fn ->
                 RoomAuthority.detach_connection(authority, attached, self())
               end)

      replacement = attach_command(plan, room, caller, "greeting-reconnect")
      assert {:ok, _} = TestTransferConnection.attach(replacement, sink)
      CallEngine.TestCallStartup.await_ready(room.room_id)
      refute_receive {:test_agent_runtime_stream, _, _}, 0

      assert :ok =
               TestTransferConnection.send_text(
                 send_command(plan, room, caller, "greeting-reconnect", "Hello after reconnect")
               )

      assert_receive {:test_agent_runtime_stream, model, request}
      assert Enum.map(request.messages, & &1.role) == [:system, :user]
      assert JSON.decode!(List.last(request.messages).content)["agent_mode"] == "listener"
      {:ok, response} = ModelResponse.new(text: TestDialogue.speaker("Hello."))
      send(model, {:test_agent_runtime_response, {:ok, response}})
      end_room(plan, room)
    end
  end

  test "interrupted history retains completed TTS segments and omits the unplayed remainder" do
    configure_speech_runtime()
    configure_agent_runtime_provider()

    plan =
      compile_plan(
        agent_text_to_speech: true,
        opening_audio: nil,
        first_message: %{mode: "wait_for_input"}
      )

    caller = Map.fetch!(plan.participants, plan.entry_caller)
    {:ok, room} = CallEngine.TestCallStartup.start_call_raw(plan)
    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    connection = "conn-settled-prefix"

    assert {:ok, _attachment} =
             TestTransferConnection.attach(attach_command(plan, room, caller, connection), sink)

    assert_receive {:test_tts_transport_started, voice, _}, 1_000
    CallEngine.TestCallStartup.await_ready(room.room_id)
    assert_receive {:test_stt_transport_started, stt, _}

    assert :ok =
             TestTransferConnection.send_text(
               send_command(plan, room, caller, connection, "Tell me two things")
             )

    assert_receive {:test_agent_runtime_stream, provider, _}
    {:ok, response} = ModelResponse.new(text: TestDialogue.speaker("First. Second."))
    send(provider, {:test_agent_runtime_response, {:ok, response}})
    assert_receive {:test_tts_control, ^voice, first_speak}
    assert JSON.decode!(first_speak)["text"] == "First."
    assert_receive {:test_tts_control, ^voice, _flush}
    complete_speech(voice, sink, "settled-first", :conversation)
    assert_receive {:test_tts_control, ^voice, second_speak}
    assert JSON.decode!(second_speak)["text"] == "Second."
    assert_receive {:test_tts_control, ^voice, _flush}

    TestTextToSpeechTransport.deliver_control(
      voice,
      JSON.encode!(%{
        "type" => "SpeechStarted",
        "request_id" => "req",
        "speech_id" => "settled-second"
      })
    )

    onset = %{
      type: "TurnInfo",
      request_id: "prefix-interruption",
      sequence_id: 1,
      event: "StartOfTurn",
      turn_index: 1,
      audio_window_start: 0.0,
      audio_window_end: 1.0,
      transcript: "Actually, stop",
      words: [],
      end_of_turn_confidence: 0.99
    }

    TestSpeechToTextTransport.deliver(stt, JSON.encode!(onset))
    assert_receive {:vxpipe_event, %CallEngine.Event.AgentTurnInterrupted{}}
    refute_receive {:test_agent_runtime_stream, _, _}, 0

    TestSpeechToTextTransport.deliver(
      stt,
      JSON.encode!(Map.merge(onset, %{event: "EndOfTurn", sequence_id: 2, trigger: "model"}))
    )

    assert_receive {:test_agent_runtime_stream, next_provider, request}
    assistants = Enum.filter(request.messages, &(&1.role == :assistant))
    assert [spoken] = Enum.map(assistants, &JSON.decode!(&1.content))

    assert spoken == %{
             "type" => "participant_message",
             "agent_mode" => "speaker",
             "participant_id" =>
               Map.fetch!(plan.participants, plan.entry_receiver).participant_id,
             "message" => "First."
           }

    assert JSON.decode!(List.last(request.messages).content) == %{
             "type" => "participant_message",
             "participant_id" => caller.participant_id,
             "agent_mode" => "speaker",
             "message" => "Actually, stop"
           }

    assert Enum.any?(request.messages, fn message ->
             message.origin == :caller and
               JSON.decode!(message.content)["message"] == "Tell me two things"
           end)

    {:ok, response} = ModelResponse.new(text: TestDialogue.speaker("Okay."))
    send(next_provider, {:test_agent_runtime_response, {:ok, response}})
    end_room(plan, room)
  end

  test "asks the model for a generated greeting only after the caller attaches" do
    configure_speech_runtime()
    configure_agent_runtime_provider()

    plan =
      compile_plan(
        agent_text_to_speech: true,
        opening_audio: nil,
        first_message: %{mode: "generated"}
      )

    caller = Map.fetch!(plan.participants, plan.entry_caller)

    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan)
    refute_receive {:test_agent_runtime_stream, _provider, _request}

    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    command = attach_command(plan, room, caller, "conn-generated-greeting")
    assert {:ok, _attachment} = TestTransferConnection.attach(command, sink)
    assert_receive {:test_tts_transport_started, tts_transport, _connection}, 1_000
    assert_receive {:test_stt_transport_started, _stt_transport, _connection}

    assert_eventually_open(plan)
    assert_receive {:test_agent_runtime_stream, provider, request}
    prompt = List.last(request.messages)
    assert prompt.role == :user
    assert prompt.origin == :engine

    assert JSON.decode!(prompt.content) == %{
             "type" => "platform_event",
             "event" => "greeting_request",
             "data" => %{},
             "agent_mode" => "listener"
           }

    assert {:ok, response} =
             ModelResponse.new(text: TestDialogue.speaker("Welcome from the model."))

    send(provider, {:test_agent_runtime_response, {:ok, response}})

    assert_receive {:vxpipe_event, %TextOutput{text: "Welcome from the model."}}
    assert_receive {:test_tts_control, ^tts_transport, greeting_speak}

    assert JSON.decode!(greeting_speak) == %{
             "text" => "Welcome from the model.",
             "type" => "Speak"
           }
  end

  defp supervised_child(supervisor, module) do
    children = Supervisor.which_children(supervisor)

    assert {_id, pid, _type, _modules} =
             Enum.find(children, fn {_, _, _, modules} -> module in modules end)

    pid
  end

  defp flush_startup_progress do
    receive do
      {:opening_audio_telemetry, @startup_progress, _, _} -> flush_startup_progress()
    after
      0 -> :ok
    end
  end

  defp await_startup_blocker(kind, deadline) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {:opening_audio_telemetry, @startup_progress, _, %{blockers: blockers}} ->
        if kind in blockers, do: :ok, else: await_startup_blocker(kind, deadline)
    after
      remaining -> flunk("Startup did not report the expected blocker")
    end
  end

  defp await_initial_resource_observation(authority, deadline) do
    if :sys.get_state(authority).startup.resources_ready? do
      :ok
    else
      assert System.monotonic_time(:millisecond) < deadline

      receive do
      after
        5 -> await_initial_resource_observation(authority, deadline)
      end
    end
  end

  defp await_output_observation(authority, connection_id, deadline) do
    state = :sys.get_state(authority)
    wait = Map.get(state.startup.waits, connection_id)

    if match?(%{status: status} when status != :checking, wait) do
      :ok
    else
      assert System.monotonic_time(:millisecond) < deadline, "caller output did not become ready"

      receive do
      after
        5 -> await_output_observation(authority, connection_id, deadline)
      end
    end
  end

  defp compile_plan(options \\ []) do
    opening_credential_name = Keyword.get(options, :opening_credential_name, "default")

    opening_voice =
      Map.put(
        %{
          provider: "deepgram",
          model: "flux-opening-voice",
          options: %{encoding: "linear16", sample_rate: 48_000}
        },
        :credential_name,
        opening_credential_name
      )

    receiver =
      if Keyword.get(options, :receiver) == :human do
        %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        }
      else
        voice =
          if Keyword.get(options, :agent_text_to_speech, false) do
            %{
              provider: "deepgram",
              model: "flux-plan-voice",
              options: %{encoding: "linear16", sample_rate: 48_000}
            }
          else
            %{provider: "morse", model: "morse"}
          end

        capabilities = %{
          model_inference: %{
            provider: "fixture",
            model: Keyword.get(options, :model, "test:scripted")
          },
          text_to_speech: voice
        }

        %{
          type: "agent",
          prompt: "Answer clearly.",
          first_message: Keyword.get(options, :first_message, %{mode: "wait_for_input"}),
          capabilities: capabilities,
          tools: %{},
          transfers: []
        }
      end

    flow_input = %{
      schema_version: FlowDefinition.schema_version(),
      wait_sounds: Keyword.get(options, :wait_sounds),
      media_policy: %{record_audio: Keyword.get(options, :record_audio, false)},
      incoming_call: %{caller: "caller", handled_by: "receiver"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{
            provider: "deepgram",
            model: "flux-general-multi",
            options: %{encoding: "opus", sample_rate: 48_000}
          },
          text_to_speech: opening_voice
        }
      },
      call_variables: %{sections: %{}},
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "receiver" => receiver
      },
      limits: %{max_duration_ms: 60_000}
    }

    flow_input =
      case Keyword.fetch(options, :entry) do
        {:ok, entry} ->
          update_in(
            flow_input,
            [:participants],
            &Map.merge(&1, %{"__entry__" => entry, "alternate" => receiver})
          )

        :error ->
          flow_input
      end

    entry = Map.get(flow_input.participants, "__entry__", %{type: "entry"})

    opening =
      Keyword.get(options, :opening_audio, %{type: "text", text: "This call may be recorded."})

    entry = if opening, do: Map.put(entry, :opening, opening), else: entry
    edit_source = Keyword.get(options, :edit_source, &Function.identity/1)
    flow_input = flow_input |> put_in([:participants, "__entry__"], entry) |> edit_source.()

    assert {:ok, flow} =
             FlowDefinition.new(flow_input, resource_id: "flow-opening", revision: 1)

    assert {:ok, invocation} =
             CallInvocation.new(
               %{
                 flow: %{id: "flow-opening", revision: 1},
                 initial_variables: %{},
                 transport: %{type: "web"}
               },
               tenant_id: "tenant-opening",
               actor_id: "actor-opening",
               call_id: unique_id("call"),
               room_id: unique_id("room")
             )

    registries = %{
      host_tools: %{}
    }

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, registries)

    on_exit(fn ->
      case Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id}) do
        [{authority, _}] ->
          try do
            GenServer.stop(authority, :shutdown)
          catch
            :exit, {:noproc, _call} -> :ok
          end

        [] ->
          :ok
      end
    end)

    plan
  end

  # The model request above is left unanswered; end the room so its deadline cannot fire
  # during a later test.
  defp end_room(plan, room) do
    assert {:ok, monitor} =
             CallEngine.monitor_room(plan.tenant_id, plan.room_id, room.incarnation_id)

    assert :ok = CallEngine.end_call(plan.tenant_id, plan.room_id, room.incarnation_id)
    assert_receive {:DOWN, ^monitor, :process, _pid, _reason}, 1_000
  end

  defp attach_command(plan, room, caller, connection_id) do
    assert {:ok, command} =
             AttachConnection.new(
               tenant_id: plan.tenant_id,
               actor_id: plan.actor_id,
               room_id: plan.room_id,
               incarnation_id: room.incarnation_id,
               participant_id: caller.participant_id,
               connection_id: connection_id,
               deadline: future_deadline()
             )

    command
  end

  defp send_command(plan, room, caller, connection_id, content) do
    assert {:ok, command} =
             SendText.new(
               tenant_id: plan.tenant_id,
               actor_id: plan.actor_id,
               room_id: plan.room_id,
               incarnation_id: room.incarnation_id,
               participant_id: caller.participant_id,
               connection_id: connection_id,
               correlation_id: unique_id("turn"),
               content: content,
               deadline: future_deadline()
             )

    command
  end

  defp audio_frame(plan, room, caller, sequence_number, connection_id \\ "conn-opening") do
    %AudioFrame{
      tenant_id: plan.tenant_id,
      room_id: plan.room_id,
      incarnation_id: room.incarnation_id,
      participant_id: caller.participant_id,
      connection_id: connection_id,
      track_id: "embedded",
      codec: :opus,
      sample_rate: 48_000,
      channels: 1,
      sequence_number: sequence_number,
      timestamp: sequence_number * 960,
      payload: <<sequence_number>>,
      received_at: System.monotonic_time(:millisecond)
    }
  end

  defp assert_eventually_open(plan) do
    room_id = plan.room_id
    assert_receive {:test_call_ready, ^room_id}, 1_000
    assert RoomAuthority.input_admission(plan.tenant_id, plan.room_id) == :open
  end

  defp complete_speech(tts_transport, sink, speech_id, scope \\ :private) do
    TestTextToSpeechTransport.deliver_control(
      tts_transport,
      JSON.encode!(%{"type" => "SpeechStarted", "request_id" => "req", "speech_id" => speech_id})
    )

    TestTextToSpeechTransport.deliver_audio(tts_transport, <<1, 0, 2, 0>>)
    assert_receive {:test_audio_output, ^sink, %{audio_scope: ^scope, correlation_id: turn}}

    TestTextToSpeechTransport.deliver_control(
      tts_transport,
      JSON.encode!(%{
        "type" => "SpeechMetadata",
        "request_id" => "req",
        "speech_id" => speech_id
      })
    )

    assert_receive {:test_audio_output_finish, ^sink, ^turn}
    :ok = TestAudioOutputSink.playback_started(sink)
    :ok = TestAudioOutputSink.playback_completed(sink)
  end

  defp configure_opening_audio(response) do
    original = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)
    cache = start_supervised!({AssetCache, maximum_entries: 8, maximum_bytes: 4_194_304})

    opening_audio = [
      cache: cache,
      fetcher: {TestOpeningAudioFetcher, [observer: self(), response: response]},
      maximum_bytes: 256,
      maximum_duration_ms: 1_000,
      timeout_ms: 1_000
    ]

    Application.put_env(
      :vxpipe_call_engine,
      Vxpipe.CallEngine.Application,
      Keyword.put(original, :opening_audio, opening_audio)
    )

    on_exit(fn ->
      Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, original)
    end)
  end

  defp wave(pcm) do
    format =
      <<1::little-16, 1::little-16, 48_000::little-32, 96_000::little-32, 2::little-16,
        16::little-16>>

    body =
      "fmt " <>
        <<byte_size(format)::little-32>> <>
        format <>
        "data" <>
        <<byte_size(pcm)::little-32>> <> pcm

    "RIFF" <> <<byte_size(body) + 4::little-32>> <> "WAVE" <> body
  end

  defp configure_speech_runtime(options \\ []) do
    original = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    opening_audio_cache =
      start_supervised!(
        {AssetCache, maximum_entries: 8, maximum_bytes: 4_194_304},
        id: :speech_runtime_opening_audio_cache
      )

    speech_to_text = [
      providers: %{
        Vxpipe.Providers.Deepgram.STTSession => [
          enabled: true,
          wire_module: TestSpeechToTextTransport,
          wire_options: [observer: self(), ready_on_start: true],
          media_ingress: [
            maximum_frames: 8,
            maximum_bytes: 1_024,
            maximum_age_ms: 1_000,
            maximum_consecutive_overflows: 2
          ]
        ]
      }
    ]

    text_to_speech = [
      providers: %{
        Vxpipe.Providers.Deepgram.TTSSession => [
          enabled: true,
          wire_module: TestTextToSpeechTransport,
          wire_options: [
            observer: self(),
            ready_on_start: Keyword.get(options, :tts_ready?, true)
          ],
          maximum_requests: 2
        ]
      }
    ]

    Application.put_env(
      :vxpipe_call_engine,
      Vxpipe.CallEngine.Application,
      original
      |> Keyword.update!(:opening_audio, &Keyword.put(&1, :cache, opening_audio_cache))
      |> Keyword.put(:speech_to_text, speech_to_text)
      |> Keyword.put(:text_to_speech, text_to_speech)
    )

    on_exit(fn ->
      Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, original)
    end)
  end

  defp configure_recording_clock(clock) do
    original = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    settings =
      Keyword.update!(original, :room_mixer, fn settings ->
        settings
        |> Keyword.delete(:playout_delay_ms)
        |> Keyword.put(:clock_origin_ms, 0)
        |> Keyword.put(:clock, fn -> :atomics.get(clock, 1) end)
      end)

    Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, settings)

    on_exit(fn ->
      Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, original)
    end)
  end

  defp recording_frame(plan, room, caller, timestamp) do
    policy =
      room.incarnation_id
      |> Vxpipe.CallEngine.MediaPolicy.Authority.whereis()
      |> Vxpipe.CallEngine.MediaPolicy.Authority.snapshot()

    %Vxpipe.CallEngine.Media.NormalizedFrame{
      tenant_id: plan.tenant_id,
      room_id: plan.room_id,
      incarnation_id: room.incarnation_id,
      source_participant_id: caller.participant_id,
      connection_id: "conn-opening-recording",
      track_id: "embedded",
      sequence_number: div(timestamp, 960),
      timestamp: timestamp,
      policy_revision:
        Vxpipe.CallEngine.MediaPolicy.Snapshot.interval(
          policy,
          :audio_input,
          caller.participant_id
        ),
      sample_rate: 48_000,
      channels: 1,
      payload: :binary.copy(<<1_000::little-signed-16>>, 960)
    }
  end

  defp configure_agent_runtime_provider(provider \\ TestAgentRuntimeModelProvider) do
    original = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    agent_runtime =
      original
      |> Keyword.fetch!(:agent_runtime)
      |> Keyword.put(:implementation, :agent_runtime)
      |> Keyword.put(:fixture, {provider, [owner: self()]})

    Application.put_env(
      :vxpipe_call_engine,
      Vxpipe.CallEngine.Application,
      Keyword.put(original, :agent_runtime, agent_runtime)
    )

    on_exit(fn ->
      Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, original)
    end)
  end

  def handle_opening_audio_telemetry(event, measurements, metadata, test) do
    send(
      test,
      {:opening_audio_telemetry, event, measurements, Map.put(metadata, :emitter, self())}
    )
  end

  defp attach_opening_audio_telemetry do
    handler_id = {__MODULE__, make_ref()}

    :ok =
      :telemetry.attach_many(
        handler_id,
        [@opening_audio_stop_event, @startup_progress, @startup_stop],
        &__MODULE__.handle_opening_audio_telemetry/4,
        self()
      )

    on_exit(fn -> :telemetry.detach(handler_id) end)
  end

  defp future_deadline, do: DateTime.add(DateTime.utc_now(), 5, :second)

  defp unique_id(prefix), do: "#{prefix}-#{System.unique_integer([:positive, :monotonic])}"
end
