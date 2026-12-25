defmodule Vxpipe.CallEngine.DataRequest.STSRoomTest do
  use ExUnit.Case, async: false
  alias Vxpipe.CallEngine.{CallInvocation, FlowDefinition, FlowDefinitionCompiler}
  alias Vxpipe.CallEngine.Command.AttachConnection

  alias Vxpipe.CallEngine.{
    TestAudioOutputSink,
    TestCallStartup,
    TestDuplexClock,
    TestTransferConnection
  }

  alias Vxpipe.Providers.MorseCode.{STSSession, DuplexSTSSession}
  alias Vxpipe.CallEngine.Event.{AgentTurnCompleted, ParticipantTranscription, TextOutput}
  alias Vxpipe.CallEngine.TestDataRequestVoice, as: Voice
  alias Vxpipe.CallEngine.TestDataRequestAccount, as: Account

  setup tags do
    original = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    Application.put_env(
      :vxpipe_call_engine,
      Vxpipe.CallEngine.Application,
      Keyword.put(original, :speech_to_speech,
        providers: %{STSSession => [enabled: true], DuplexSTSSession => [enabled: true]}
      )
    )

    on_exit(fn ->
      Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, original)
    end)

    if tags[:deliver], do: Vxpipe.CallEngine.TestDataRequestHTTP.configure()

    plan =
      compile_plan(
        tags[:model] || "morse",
        tags[:seconds] || 120,
        tags[:bursts],
        tags[:account],
        tags[:retry_mode] || "agent"
      )

    caller = Map.fetch!(plan.participants, plan.entry_caller)
    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    assert {:ok, room} = TestCallStartup.start_call(plan)
    command = attach_command(plan, room, caller)
    track = %{track_id: "microphone", codec: :linear16, sample_rate: 16_000, channels: 1}
    assert {:ok, attachment} = TestTransferConnection.attach(command, sink, input_track: track)
    assert Map.has_key?(attachment, :speech_to_speech_input)
    assert attachment.media_ingress == nil
    TestCallStartup.await_ready(plan.room_id, sink)

    ctx = Voice.context(plan, room, caller, command.connection_id) |> Map.put(:sink, sink)

    if tags[:bursts] do
      # Keep the published options valid and switch only the test transport's clock.
      cap = :sys.get_state(ctx.authority).speech_to_speech_capability.pid
      provider = Vxpipe.CallEngine.Speech.Session.provider(:sys.get_state(cap).session)
      :sys.replace_state(provider, &%{&1 | clock: :manual})
    end

    if tags[:waiting], do: ctx, else: Voice.request(ctx)
  end

  alias Vxpipe.CallEngine.RoomAuthority.DataWait
  alias Vxpipe.CallEngine.Speech.{Event, Session}
  alias Vxpipe.CallEngine.Speech.Duplex.OutputSegmenter

  # Use a real native room with a controlled session. Only the test provider
  # emits the ordered speech events. Duplex requires an explicit response
  # boundary so closing input alone does not allocate output.
  defp emit(provider, turn, kind, opts \\ []) do
    _ =
      :sys.replace_state(provider, fn state ->
        args = Keyword.put(opts, :turn_ref, turn)

        fields =
          if kind == :turn_ended,
            do: Keyword.put(args, :endpointing, state.descriptor.endpointing),
            else: args

        :ok = Event.emit(state.channel, kind, fields)
        state
      end)
  end

  defp expect_state(authority, check, deadline) do
    state = :sys.get_state(authority)

    cond do
      check.(state) ->
        :ok

      System.monotonic_time(:millisecond) >= deadline ->
        flunk("caller transition never committed")

      true ->
        expect_state(authority, check, deadline)
    end
  end

  for outcome <- [:played, :interrupted, :busy] do
    @tag outcome: outcome,
         bursts: outcome == :busy,
         waiting: true,
         deliver: true,
         model: "morse-duplex"
    test "a lookup proposed during a spoken preamble waits for playback (#{outcome})",
         ctx do
      alias Vxpipe.CallEngine.Capability.SpeechToSpeech
      cap = :sys.get_state(ctx.authority).speech_to_speech_capability.pid
      provider = Session.provider(:sys.get_state(cap).session)
      :sys.replace_state(provider, &%{&1 | clock: :manual})
      turn = make_ref()
      emit(provider, turn, :speech_started)
      emit(provider, turn, :input_transcript, text: "Check now", final: true)
      emit(provider, turn, :turn_ended, text: "")
      assert_receive {:vxpipe_event, %Vxpipe.CallEngine.Event.ParticipantTurnCompleted{}}, 1_000
      assert :ok = SpeechToSpeech.push_text(cap, "HI")
      duration = next_burst(ctx.sink, provider)

      # A busy preamble still has speech in the provider, before a second turn starts.
      if ctx.outcome != :busy, do: assert(:done = advance_silence(provider))
      assert :sys.get_state(cap).pending_turns == []

      if ctx.outcome == :busy,
        do: assert(:busy == DuplexSTSSession.data_output_boundary(provider)),
        else: assert(:idle == DuplexSTSSession.data_output_boundary(provider))

      assert :ok = SpeechToSpeech.push_text(cap, "TOOL data_request {}")
      assert_receive {:vxpipe_event, %Vxpipe.CallEngine.Event.ToolCallStarted{}}, 1_000

      expect_state(
        ctx.authority,
        fn state ->
          Enum.any?(state.sts_turns, fn {_, turn} -> not is_nil(turn.lookup) end)
        end,
        System.monotonic_time(:millisecond) + 1_000
      )

      assert :sys.get_state(ctx.writer).requests.attempts == %{}

      case ctx.outcome do
        :interrupted ->
          [output] = Map.values(:sys.get_state(ctx.authority).sts_turns)
          assert {:ok, _} = SpeechToSpeech.interrupt(cap)
          assert_receive {:vxpipe_event, %Vxpipe.CallEngine.Event.AgentTurnInterrupted{}}, 1_000

          send(
            ctx.authority,
            {:vxpipe_sts_turn_completed, cap, output.agent_id, output.provider_turn,
             output.source_sequence}
          )

        :busy ->
          play_burst(ctx.sink, duration)

        :played ->
          play_burst(ctx.sink, duration)
          assert_received {:vxpipe_event, %TextOutput{text: "RECEIVED HI", will_be_spoken: true}}
      end

      if ctx.outcome == :played do
        assert_receive {:registered, worker, _}, 2_000
        send(worker, :registered)
        assert_receive {:sent, ^worker, _}
        send(worker, {:ack, 202})
      else
        assert_receive {:vxpipe_event, %Vxpipe.CallEngine.Event.ToolCallFailed{}}, 1_000
        assert :sys.get_state(ctx.writer).requests.attempts == %{}
      end

      refute_received {:registered, _, _}
    end
  end

  @tag waiting: true, deliver: true, model: "morse-duplex"
  test "one native proposal dispatches once after the matching caller final and end", ctx do
    cap = :sys.get_state(ctx.authority).speech_to_speech_capability.pid
    provider = Session.provider(:sys.get_state(cap).session)
    turn = make_ref()
    emit(provider, turn, :speech_started)
    deadline = System.monotonic_time(:millisecond) + 2_500
    expect_state(ctx.authority, &(map_size(&1.sts_caller_turns) == 1), deadline)

    assert :ok =
             Vxpipe.CallEngine.Capability.SpeechToSpeech.push_text(cap, "TOOL data_request {}")

    expect_state(
      ctx.authority,
      fn state ->
        Enum.any?(state.sts_caller_turns, fn {_, turn} -> not is_nil(turn.lookup) end)
      end,
      deadline
    )

    refute_received {:registered, _, _}
    emit(provider, turn, :input_transcript, text: "Check now", final: true)
    emit(provider, turn, :turn_ended, text: "")
    assert_receive {:registered, worker, attempt}, 2_000
    send(worker, :registered)
    assert_receive {:sent, ^worker, body}, 1_000
    assert body["request_id"] == attempt.id
    send(worker, {:ack, 202})
    refute_received {:registered, _, _}
  end

  for boundary <- [
        :cut_short,
        :prior_interruption,
        :late_prior,
        :multiple_prior,
        :before_both,
        :after_final,
        :after_end,
        :empty,
        :superseded,
        :missing,
        :older_final
      ] do
    @tag waiting: true, model: "morse-duplex", boundary: boundary
    test "native lookup proposed #{boundary} awaits only its own completed speech", ctx do
      turn = make_ref()
      cap = :sys.get_state(ctx.authority).speech_to_speech_capability.pid
      provider = Session.provider(:sys.get_state(cap).session)
      older = make_ref()

      prior = make_ref()

      if ctx.boundary in [:prior_interruption, :late_prior, :multiple_prior] do
        earlier = if ctx.boundary == :multiple_prior, do: [make_ref(), make_ref()], else: []

        for ref <- earlier do
          emit(provider, ref, :speech_started)
          emit(provider, ref, :turn_ended, text: "")
        end

        expect_state(
          ctx.authority,
          &(map_size(&1.sts_caller_turns) == length(earlier)),
          System.monotonic_time(:millisecond) + 1_000
        )

        send(
          ctx.authority,
          {:vxpipe_sts_turn_started, cap, ctx.context.agent_participant_id, prior, 1}
        )

        _ = :sys.get_state(ctx.authority)

        for ref <- earlier,
            do: emit(provider, ref, :input_transcript, text: "Earlier", final: true)
      end

      if ctx.boundary == :older_final do
        emit(provider, older, :speech_started)
        emit(provider, older, :turn_ended, text: "")
      end

      emit(provider, turn, :speech_started)

      if ctx.boundary == :older_final do
        emit(provider, older, :input_transcript, text: "Earlier", final: true)
      end

      final = fn ->
        emit(provider, turn, :input_transcript,
          text: if(ctx.boundary == :empty, do: "", else: "Please check now"),
          final: true
        )
      end

      close = fn -> emit(provider, turn, :turn_ended, text: "") end
      if ctx.boundary == :after_final, do: final.()
      if ctx.boundary == :after_end, do: close.()

      expect_state(
        ctx.authority,
        &(Map.keys(&1.sts_caller_turns) == [turn]),
        System.monotonic_time(:millisecond) + 2_000
      )

      [current] = Map.values(:sys.get_state(ctx.authority).sts_caller_turns)

      context =
        Map.merge(ctx.context, %{
          request_origin: :sts,
          native_turn: current.command_id,
          deadline_ms: System.monotonic_time(:millisecond) + 1200
        })

      task = Task.async(fn -> DataWait.request(context) end)
      ref = task.ref
      refute_receive {^ref, _}, 80
      assert :sys.get_state(ctx.writer).requests.attempts == %{}

      if ctx.boundary in [:cut_short, :prior_interruption] do
        expect_state(
          ctx.authority,
          &(not is_nil(&1.sts_caller_turns[turn].lookup)),
          System.monotonic_time(:millisecond) + 500
        )

        output = prior
        agent = ctx.context.agent_participant_id

        if ctx.boundary == :cut_short,
          do: send(ctx.authority, {:vxpipe_sts_turn_started, cap, agent, output, 1})

        send(ctx.authority, {:vxpipe_sts_interrupted, cap, agent, output, 0, nil, 1})
        send(ctx.authority, {:vxpipe_sts_turn_completed, cap, agent, output, 1})
      end

      if ctx.boundary == :superseded, do: emit(provider, make_ref(), :speech_started)
      unless ctx.boundary in [:after_final, :missing], do: final.()
      if ctx.boundary == :after_final, do: final.()
      unless ctx.boundary == :after_end, do: close.()

      if ctx.boundary in [:late_prior, :multiple_prior] do
        expect_state(
          ctx.authority,
          &(map_size(&1.sts_caller_turns) == 0),
          System.monotonic_time(:millisecond) + 500
        )

        send(
          ctx.authority,
          {:vxpipe_sts_interrupted, cap, ctx.context.agent_participant_id, prior, 0, nil, 1}
        )
      end

      if ctx.boundary in [:empty, :superseded, :missing, :cut_short] do
        assert {:error, _} = Task.await(task, 2_000)

        if ctx.boundary == :missing do
          final.()

          expect_state(
            ctx.authority,
            &(map_size(&1.sts_caller_turns) == 0),
            System.monotonic_time(:millisecond) + 1_000
          )
        end

        assert :sys.get_state(ctx.writer).requests.attempts == %{}
      else
        assert {:dispatch, attempt} = Task.await(task, 2_000)
        assert Map.keys(:sys.get_state(ctx.writer).requests.attempts) == [attempt.id]
      end
    end
  end

  @tag :lookup_rejoin
  test "a generic agent joining with the departed ID cannot inherit its request", ctx do
    Voice.rejoin_without_activation(ctx)
    assert {:ok, %{failure_reason: :participant_unavailable} = failure} = Voice.respond(ctx)
    assert {:ok, ^failure} = Voice.respond(ctx)

    assert %{"crm" => %{"found" => nil}} =
             Vxpipe.CallEngine.CallVariables.briefing_values(ctx.writer)

    assert :sys.get_state(ctx.authority).data_events == []
  end

  for success <- [true, false] do
    @success success
    @tag account: true, deliver: true, waiting: true
    test "native host dispatch requires the authenticated account, success=#{@success}", ctx do
      alias Vxpipe.CallEngine.Capability.SpeechToSpeech
      alias Vxpipe.CallEngine.Event.{ToolCallCompleted, ToolCallFailed}
      Account.observe(ctx.room)
      cap = :sys.get_state(ctx.authority).speech_to_speech_capability.pid

      attempt = fn reference ->
        args = JSON.encode!(%{"reference" => reference})
        assert :ok = SpeechToSpeech.push_text(cap, "TOOL account " <> args)
      end

      deny = fn reference ->
        attempt.(reference)
        assert_receive {:vxpipe_event, %ToolCallFailed{name: "account"}}, 1_000
        refute_received {:acted, _, _}
        _ = :sys.get_state(ctx.authority)
      end

      deny.("ref_1")
      ctx = Voice.request(ctx)
      ctx = put_in(ctx.values["crm"]["found"], @success)
      assert {:ok, _} = Voice.respond(ctx)
      assert_receive {:test_audio_output_finish, _, _}, 2_000
      finish(ctx.sink, if(@success, do: "DATA READY", else: "REJECTED"))
      deny.("another")

      if @success do
        attempt.("ref_1")
        assert_receive {:acted, "ref_1", activation}, 1_000
        assert activation == ctx.context.activation_id
        assert_receive {:vxpipe_event, %ToolCallCompleted{name: "account"}}, 1_000
        assert {:ok, _} = Account.invalidate(ctx)
      end

      deny.("ref_1")
    end
  end

  for model <- ["morse", "morse-duplex"] do
    @tag waiting: true, deliver: true, model: model
    test "#{model} announces a new request before private wait playback", ctx do
      alias Vxpipe.CallEngine.Capability.SpeechToSpeech
      cap = :sys.get_state(ctx.authority).speech_to_speech_capability.pid
      clock = reply_clock(ctx)
      assert :ok = SpeechToSpeech.push_text(cap, "TOOL data_request {}")
      assert_receive {:registered, worker, attempt}, 1_000
      send(worker, :registered)
      assert_receive {:sent, ^worker, body}, 1_000
      assert body["request_id"] == attempt.id
      send(worker, {:ack, 202})
      remaining = advance_reply(clock)
      assert_receive {:test_audio_output_finish, _, _}, remaining
      refute_received {:test_audio_output, _, %{audio_scope: :private}}
      finish(ctx.sink, "CHECKING")

      assert_receive {:test_audio_output, _,
                      %{audio_scope: :private, reply_to: pid, correlation_id: audio}},
                     1_000

      assert {:error, :held} = SpeechToSpeech.push_text(cap, "HELLO")
      ref = Process.monitor(pid)
      assert {:ok, _} = Voice.respond(Map.put(ctx, :id, attempt.id))
      assert_receive {:test_audio_output_interrupt, _, ^audio, _}, 1_000
      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 1_000
      remaining = advance_reply(clock)
      assert_receive {:test_audio_output_finish, _, reply} when reply != audio, remaining
      finish(ctx.sink, "DATA READY")
    end
  end

  @tag waiting: true, deliver: true
  test "an early decision leaves native playback and the caller gate intact until the cue ends",
       ctx do
    alias Vxpipe.CallEngine.Capability.SpeechToSpeech
    cap = :sys.get_state(ctx.authority).speech_to_speech_capability.pid
    assert :ok = SpeechToSpeech.push_text(cap, "TOOL data_request {}")
    assert_receive {:registered, worker, attempt}, 1_000
    send(worker, :registered)
    assert_receive {:sent, ^worker, _}
    ctx = Map.put(ctx, :id, attempt.id)
    assert {:ok, %{queued_at: nil} = first} = Voice.respond(ctx)
    assert {:ok, ^first} = Voice.respond(ctx)
    send(worker, {:ack, 503})
    assert_receive {:test_audio_output_finish, _, _}, 2_000
    assert {:error, :held} = SpeechToSpeech.push_text(cap, "HI")
    finish(ctx.sink, "CHECKING")
    assert_receive {:test_audio_output_finish, _, _}, 2_000
    refute_received {:test_audio_output, _, %{audio_scope: :private}}
    finish(ctx.sink, "DATA READY")
    assert {:ok, %{queued_at: %DateTime{}}} = Voice.respond(ctx)
    refute_received {:sent, _, _}
  end

  @tag waiting: true, deliver: true, seconds: 1, retry_mode: "automatic"
  test "native playout starts one engine retry without a second model tool call", ctx do
    {first, audio, _} = automatic_notice(ctx)
    refute_receive {:registered, _, _}, 1_100
    finish(ctx.sink, "TIMEOUT")
    refute_receive {:registered, _, _}, 800
    assert_receive {:registered, worker, retry}, 1_500
    assert retry.retry? and first.id != retry.id
    send(worker, :registered)
    assert_receive {:sent, ^worker, _}
    send(worker, {:ack, 202})

    assert_receive {:test_audio_output, _, %{audio_scope: :private, correlation_id: next}}
                   when next != audio,
                   1_000

    assert {:ok, _} = Voice.respond(Map.put(ctx, :id, retry.id))
    assert_receive {:test_audio_output_interrupt, _, ^next, _}, 1_000
    assert_receive {:test_audio_output_finish, _, final} when final != next, 2_000
    finish(ctx.sink, "DATA READY")
    refute_received {:registered, _, _}
  end

  @tag waiting: true, deliver: true, seconds: 1, retry_mode: "automatic", account: :unprotected
  test "a side effect from the native announcement cannot run or authorize another lookup", ctx do
    alias Vxpipe.CallEngine.Capability.SpeechToSpeech
    Account.observe(ctx.room)
    {_first, _audio, cap} = automatic_notice(ctx)
    finish(ctx.sink, "TIMEOUT")

    # Each proposal blocks caller input until the room returns its rejection to the provider.
    [first, second] =
      for reference <- ["example", "second"] do
        assert :ok =
                 SpeechToSpeech.push_text(
                   cap,
                   "TOOL account " <> JSON.encode!(%{"reference" => reference})
                 )

        assert_receive {:vxpipe_event,
                        %Vxpipe.CallEngine.Event.ToolCallFailed{
                          name: "account",
                          reason: :unauthorized,
                          tool_call_id: id
                        }},
                       1_000

        id
      end

    refute first == second
    refute_received {:acted, _, _}
    refute_receive {:registered, _, _}, 1_200
  end

  @tag waiting: true, deliver: true, seconds: 1, retry_mode: "automatic"
  test "a later native burst restarts the full quiet period after its own playout", ctx do
    alias Vxpipe.CallEngine.Capability.SpeechToSpeech
    {first, _, cap} = automatic_notice(ctx)
    finish(ctx.sink, "TIMEOUT")
    refute_receive {:registered, _, _}, 500
    assert :ok = SpeechToSpeech.push_text(cap, "HI")
    assert_receive {:test_audio_output_finish, _, _}, 1_000
    finish(ctx.sink, "RECEIVED HI")
    refute_receive {:registered, _, _}, 800
    assert_receive {:registered, worker, retry}, 1_500
    assert retry.retry? and first.id != retry.id
    send(worker, :registered)
    assert_receive {:sent, ^worker, _}
    send(worker, {:ack, 202})
  end

  @tag waiting: true, deliver: true, seconds: 1, retry_mode: "automatic"
  test "a stalled native notice releases the sink for one ordinary timeout", ctx do
    {_, _, _} = automatic_notice(ctx)
    assert duration_ms(ctx.sink, 0) > 0
    %{phase: :announcing, timer: timer} = :sys.get_state(ctx.authority).data_retry
    send(ctx.authority, {:timeout, timer, :data_retry})
    assert_receive {:vxpipe_event, %Vxpipe.CallEngine.Event.AgentTurnInterrupted{}}, 1_000
    assert_receive {:test_audio_output_finish, _, _}, 1_000
    finish(ctx.sink, "TIMEOUT")
    refute_receive {:registered, _, _}, 1_100
    assert :sys.get_state(ctx.authority).data_retry == nil
  end

  @tag waiting: true, deliver: true, seconds: 1, retry_mode: "automatic"
  test "an interrupted native notice cannot be replaced by an unrelated reply", ctx do
    alias Vxpipe.CallEngine.Capability.SpeechToSpeech
    {_, _, cap} = automatic_notice(ctx)
    assert duration_ms(ctx.sink, 0) > 0
    assert {:ok, _} = SpeechToSpeech.interrupt(cap)
    assert_receive {:vxpipe_event, %Vxpipe.CallEngine.Event.AgentTurnInterrupted{}}, 1_000
    assert :sys.get_state(ctx.authority).data_retry == nil
    assert :ok = SpeechToSpeech.push_text(cap, "HI")
    assert_receive {:test_audio_output_finish, _, _}, 1_000
    finish(ctx.sink, "RECEIVED HI")
    refute_receive {:registered, _, _}, 1_100
  end

  @tag waiting: true, deliver: true, seconds: 1, retry_mode: "automatic", admission_race: true
  test "decoder activity during writer admission rolls back the unused window", ctx do
    with_native_reservation(ctx, fn cap ->
      # Onset at the speech capability before the room has received a transcript.
      :sys.replace_state(cap, &%{&1 | activity_admission: :open})
    end)
  end

  @tag waiting: true, deliver: true, seconds: 1, retry_mode: "automatic", admission_race: true
  test "new native speech while the writer reserves the retry cancels the unsent window", ctx do
    with_native_reservation(ctx, fn cap ->
      assert :ok = Vxpipe.CallEngine.Capability.SpeechToSpeech.push_text(cap, "HI")
      assert_receive {:test_audio_output_finish, _, _}, 1_000
      finish(ctx.sink, "RECEIVED HI")
    end)
  end

  @tag waiting: true, deliver: true, seconds: 1, retry_mode: "automatic", account: :unprotected
  test "tools already issued by a notice remain restricted after the room cancels it", ctx do
    alias Vxpipe.CallEngine.Capability.SpeechToSpeech
    Account.observe(ctx.room)
    {_, _, cap} = automatic_notice(ctx)
    finish(ctx.sink, "TIMEOUT")
    _ = :sys.get_state(cap)
    state = :sys.get_state(ctx.authority)
    assert state.data_retry.phase == :quiet
    :sys.suspend(ctx.authority)

    try do
      # Onset and an already produced tool call reach the room consecutively.
      send(
        ctx.authority,
        {:vxpipe_sts_speech_started, cap, ctx.context.agent_participant_id, make_ref()}
      )

      assert :ok = SpeechToSpeech.push_text(cap, ~s(TOOL account {"reference":"stale"}))

      await_proposal(
        cap,
        state.data_retry.notice.event_id,
        System.monotonic_time(:millisecond) + 1_000
      )
    after
      :sys.resume(ctx.authority)
    end

    assert_receive {:vxpipe_event, %Vxpipe.CallEngine.Event.ToolCallFailed{name: "account"}},
                   1_000

    refute_received {:acted, _, _}
    refute_received {:registered, _, _}
  end

  defp await_proposal(cap, id, deadline) do
    state = :sys.get_state(cap)
    assert state.data_retry_id == id

    if not Enum.any?(state.tool_calls, fn {_, call} -> call.name == "account" end) do
      assert System.monotonic_time(:millisecond) < deadline
      await_proposal(cap, id, deadline)
    end
  end

  defp with_native_reservation(ctx, fun) do
    {first, _, cap} = automatic_notice(ctx)
    finish(ctx.sink, "TIMEOUT")
    _ = :sys.get_state(cap)
    %{phase: :quiet, timer: timer} = :sys.get_state(ctx.authority).data_retry
    Process.cancel_timer(timer)
    :sys.suspend(ctx.writer)

    try do
      send(ctx.authority, {:timeout, timer, :data_retry})
      assert %{phase: :admitting} = :sys.get_state(ctx.authority).data_retry
      fun.(cap)
    after
      :sys.resume(ctx.writer)
    end

    refute_receive {:registered, _, _}, 400
    room = :sys.get_state(ctx.authority)
    assert room.data_deadlines == %{}
    assert room.data_wait == nil
    assert room.data_retry == nil
    life = :sys.get_state(ctx.writer).requests.owners[ctx.context.agent_participant_id].lifecycle
    assert life.id == first.id and life.attempts == 1
    refute life.pending
    assert life.wait == nil
    refute_received {:test_audio_output_finish, _, _}
  end

  @tag waiting: true, deliver: true, seconds: 1, retry_mode: "automatic", admission_race: true
  test "a late expiry of an interrupted native notice cannot cut off a newer reply", ctx do
    alias Vxpipe.CallEngine.Capability.SpeechToSpeech
    {_, _, cap} = automatic_notice(ctx)
    assert duration_ms(ctx.sink, 0) > 0
    %{phase: :announcing, timer: timer} = :sys.get_state(ctx.authority).data_retry
    :sys.suspend(ctx.authority)

    try do
      send(ctx.authority, {:timeout, timer, :data_retry})
      assert {:ok, _} = SpeechToSpeech.interrupt(cap)
      assert :ok = SpeechToSpeech.push_text(cap, "HI")
      assert_receive {:test_audio_output_finish, _, _}, 1_000
    after
      :sys.resume(ctx.authority)
    end

    assert_receive {:vxpipe_event, %Vxpipe.CallEngine.Event.AgentTurnInterrupted{}}, 1_000
    _ = :sys.get_state(cap)
    finish(ctx.sink, "RECEIVED HI")
    refute_received {:vxpipe_event, %Vxpipe.CallEngine.Event.AgentTurnInterrupted{}}
    refute_received {:registered, _, _}
  end

  defp automatic_notice(ctx) do
    alias Vxpipe.CallEngine.Capability.SpeechToSpeech
    cap = :sys.get_state(ctx.authority).speech_to_speech_capability.pid
    assert :ok = SpeechToSpeech.push_text(cap, "TOOL data_request {}")
    assert_receive {:registered, worker, first}, 1_000
    send(worker, :registered)
    assert_receive {:sent, ^worker, _}
    send(worker, {:ack, 202})
    assert_receive {:test_audio_output_finish, _, _}, 1_000
    finish(ctx.sink, "CHECKING")
    assert_receive {:test_audio_output, _, %{audio_scope: :private, correlation_id: audio}}, 1_000
    assert_receive {:test_audio_output_interrupt, _, ^audio, _}, 2_000
    assert_receive {:test_audio_output_finish, _, turn} when turn != audio, 2_000
    {first, audio, cap}
  end

  @tag waiting: true, deliver: true, seconds: 1
  test "a new native invocation after timeout announces a retry on a new window", ctx do
    alias Vxpipe.CallEngine.Capability.SpeechToSpeech
    cap = :sys.get_state(ctx.authority).speech_to_speech_capability.pid

    ids =
      for {retry?, text} <- [{false, "CHECKING"}, {true, "RETRYING"}] do
        assert :ok = SpeechToSpeech.push_text(cap, "TOOL data_request {}")
        assert_receive {:registered, worker, attempt}, 1_000
        assert attempt.retry? == retry?
        send(worker, :registered)
        assert_receive {:sent, ^worker, _}
        send(worker, {:ack, 202})
        assert_receive {:test_audio_output_finish, _, _}, 1_000
        finish(ctx.sink, text)

        assert_receive {:test_audio_output, _, %{audio_scope: :private, correlation_id: audio}},
                       1_000

        assert_receive {:test_audio_output_interrupt, _, ^audio, _}, 2_000
        assert_receive {:test_audio_output_finish, _, reply} when reply != audio, 2_000
        finish(ctx.sink, "TIMEOUT")
        refute_received {:registered, _, _}
        attempt.id
      end

    assert length(Enum.uniq(ids)) == 2

    assert :ok = SpeechToSpeech.push_text(cap, "TOOL data_request {}")

    assert_receive {:vxpipe_event,
                    %Vxpipe.CallEngine.Event.ToolCallCompleted{result: %{"status" => "exhausted"}}},
                   1_000

    refute_received {:registered, _, _}
    refute_received {:test_audio_output, _, %{audio_scope: :private}}
  end

  @tag waiting: true, model: "morse-duplex", bursts: true
  test "a reply still queued in the provider prevents an ambiguous announcement", ctx do
    cap = :sys.get_state(ctx.authority).speech_to_speech_capability.pid
    assert :ok = Vxpipe.CallEngine.Capability.SpeechToSpeech.push_text(cap, "HI")
    assert {:error, _} = Vxpipe.CallEngine.RoomAuthority.DataWait.request(ctx.context)
    assert :sys.get_state(ctx.writer).requests.attempts == %{}
  end

  for early? <- [false, true] do
    @tag waiting: true, deliver: true, model: "morse-duplex", bursts: true
    test "multi-burst CHECKING holds the caller until its final burst with early response #{early?}",
         ctx do
      alias Vxpipe.CallEngine.Capability.SpeechToSpeech
      cap = :sys.get_state(ctx.authority).speech_to_speech_capability.pid
      provider = Vxpipe.CallEngine.Speech.Session.provider(:sys.get_state(cap).session)
      assert :ok = SpeechToSpeech.push_text(cap, "TOOL data_request {}")
      assert_receive {:registered, worker, attempt}, 1_000
      send(worker, :registered)
      assert_receive {:sent, ^worker, _}
      send(worker, {:ack, 202})
      assert_receive {:vxpipe_event, %Vxpipe.CallEngine.Event.ToolCallCompleted{}}, 1_000
      duration = next_burst(ctx.sink, provider)
      if unquote(early?), do: assert({:ok, _} = Voice.respond(Map.put(ctx, :id, attempt.id)))
      play_burst(ctx.sink, duration)

      if unquote(early?) do
        # A slow provider still owns the remainder of the same utterance.
        :sys.suspend(provider)

        try do
          refute_receive {:test_audio_output, _, %{audio_scope: :private}}, 400
          assert %{cue: %{turn: {_, _}}} = :sys.get_state(ctx.authority).data_wait
        after
          :sys.resume(provider)
        end
      end

      assert :sys.get_state(ctx.authority).data_wait.cue != nil
      assert {:error, :held} = SpeechToSpeech.push_text(cap, "HELLO")
      refute_received {:test_audio_output, _, %{audio_scope: :private}}
      drain_bursts(ctx, provider)

      if unquote(early?) do
        await_release(ctx.authority, System.monotonic_time(:millisecond) + 1_000)
        refute_received {:test_audio_output, _, %{audio_scope: :private}}
      else
        assert_receive {:test_audio_output, _, %{audio_scope: :private}}, 1_000
      end
    end
  end

  defp await_release(authority, deadline) do
    if :sys.get_state(authority).data_wait do
      assert System.monotonic_time(:millisecond) < deadline
      await_release(authority, deadline)
    end
  end

  defp play_burst(sink, duration) do
    assert duration > 0
    :ok = TestAudioOutputSink.playback_progress(sink, duration, duration)
    :ok = TestAudioOutputSink.playback_completed(sink)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{}}, 1_000
  end

  # Stop the manual clock at the first closing edge. Advancing while waiting
  # for the sink to drain can start another response before playback finishes.
  defp next_burst(sink, provider) do
    assert :burst = advance_silence(provider)
    receive_burst(sink, provider, 0)
  end

  defp advance_silence(provider) do
    state = :sys.get_state(provider)

    cond do
      OutputSegmenter.burst?(state.segmenter) ->
        :burst

      is_nil(state.timeline.output) ->
        :done

      true ->
        assert :ok = DuplexSTSSession.advance(provider, state.segmenter.config.frame_ms)
        advance_silence(provider)
    end
  end

  defp receive_burst(sink, provider, bytes) do
    assert_receive {:test_audio_output, ^sink, frame} when frame.audio_scope != :private, 1_000
    bytes = bytes + byte_size(frame.payload)
    segmenter = :sys.get_state(provider).segmenter

    if OutputSegmenter.burst?(segmenter) do
      assert :ok = DuplexSTSSession.advance(provider, segmenter.config.frame_ms)
      receive_burst(sink, provider, bytes)
    else
      assert_receive {:test_audio_output_finish, ^sink, _}, 1_000
      div(bytes * 1_000, frame.sample_rate * frame.channels * 2)
    end
  end

  defp drain_bursts(ctx, provider) do
    case advance_silence(provider) do
      :done ->
        assert DuplexSTSSession.input_quiescent?(provider)
        assert :sys.get_state(ctx.authority).sts_turns == %{}

      :burst ->
        play_burst(ctx.sink, receive_burst(ctx.sink, provider, 0))
        drain_bursts(ctx, provider)
    end
  end

  @tag waiting: true
  test "the room holds native input through settlement and releases it on the same allocation",
       ctx do
    alias Vxpipe.CallEngine.Capability.SpeechToSpeech
    alias Vxpipe.CallEngine.RoomAuthority.DataWait
    cap = :sys.get_state(ctx.authority).speech_to_speech_capability.pid
    assert {:dispatch, attempt} = DataWait.request(ctx.context)
    assert {:error, :held} = SpeechToSpeech.push_text(cap, "WAIT")
    assert {:ok, _} = Voice.respond(Map.put(ctx, :id, attempt.id))
    assert_receive {:test_audio_output_finish, _, _}, 2_000
    finish(ctx.sink, "DATA READY")
    assert :ok = SpeechToSpeech.push_text(cap, "HI")
    assert_receive {:test_audio_output_finish, _, _}, 2_000
    finish(ctx.sink, "RECEIVED HI")
  end

  for {outcome, reply} <- [{true, "DATA READY"}, {false, "REJECTED"}] do
    @outcome outcome
    @reply reply
    test "native speech receives a single private decision with success=#{@outcome}", ctx do
      ctx = put_in(ctx.values["crm"]["found"], @outcome)
      assert {:ok, %{queued_at: nil}} = Voice.respond(ctx)
      assert_receive {:test_audio_output_finish, _, _}, 2_000
      assert {:ok, %{queued_at: %DateTime{}} = queued} = Voice.respond(ctx)
      assert {:ok, ^queued} = Voice.respond(ctx)
      finish(ctx.sink, @reply)
      refute_received {:vxpipe_event, %ParticipantTranscription{}}
      refute_received {:test_audio_output_finish, _, _}
      refute_received {:vxpipe_event, %TextOutput{}}
    end
  end

  test "a live update waits for the current native playout to finish", ctx do
    alias Vxpipe.CallEngine.Capability.SpeechToSpeech
    capability = :sys.get_state(ctx.authority).speech_to_speech_capability.pid
    assert :ok = SpeechToSpeech.push_text(capability, "HI")
    assert_receive {:test_audio_output_finish, _, _}, 2_000
    assert {:ok, %{queued_at: nil} = pending} = Voice.respond(ctx)
    assert {:ok, ^pending} = Voice.respond(ctx)
    refute_received {:test_audio_output_finish, _, _}
    finish(ctx.sink, "RECEIVED HI")
    assert_receive {:test_audio_output_finish, _, _}, 2_000
    finish(ctx.sink, "DATA READY")
    assert {:ok, %{queued_at: %DateTime{}}} = Voice.respond(ctx)
    refute_received {:test_audio_output_finish, _, _}
  end

  @tag model: "morse-duplex"
  test "a continuous speech session receives a single private reply on its allocation", ctx do
    clock = reply_clock(ctx)
    assert {:ok, %{queued_at: nil}} = Voice.respond(ctx)
    remaining = advance_reply(clock)
    assert_receive {:test_audio_output_finish, _, _}, remaining
    finish(ctx.sink, "DATA READY")
    assert {:ok, %{queued_at: %DateTime{}}} = Voice.respond(ctx)
    refute_received {:vxpipe_event, %ParticipantTranscription{}}
    refute_received {:test_audio_output_finish, _, _}
  end

  test "a racing native reply defers accepted input and the room resumes it once", ctx do
    capability = :sys.get_state(ctx.authority).speech_to_speech_capability.pid
    :ok = :sys.suspend(capability)

    request =
      try do
        request = :gen_server.send_request(capability, {:push_text, "HI"})
        assert {:ok, %{queued_at: nil}} = Voice.respond(ctx)
        assert {_, ^capability, _} = :sys.get_state(ctx.authority).data_dispatch
        request
      after
        :ok = :sys.resume(capability)
      end

    assert {:reply, :ok} = :gen_server.wait_response(request, 1_000)
    assert_receive {:test_audio_output_finish, _, _}, 2_000
    assert {:ok, %{queued_at: %DateTime{}} = accepted} = Voice.respond(ctx)
    finish(ctx.sink, "RECEIVED HI")
    assert_receive {:test_audio_output_finish, _, _}, 2_000
    finish(ctx.sink, "DATA READY")
    assert {:ok, ^accepted} = Voice.respond(ctx)
    refute_received {:test_audio_output_finish, _, _}
  end

  @reply_timeout_ms 15_000

  defp reply_clock(%{model: "morse-duplex", authority: authority}) do
    capability = :sys.get_state(authority).speech_to_speech_capability.pid
    TestDuplexClock.freeze(capability, @reply_timeout_ms)
  end

  defp reply_clock(_ctx), do: :realtime

  defp advance_reply(:realtime), do: @reply_timeout_ms

  defp advance_reply(clock) do
    # Dispatch is asynchronous. Only spend audio time once the provider has a reply.
    clock = TestDuplexClock.reset_budget(clock)
    expect_state(clock.provider, &(&1.timeline.output != nil), clock.deadline)
    advance_output(clock)
    max(clock.deadline - System.monotonic_time(:millisecond), 0)
  end

  # Include trailing silence so the room can release the private playback gate.
  defp advance_output(clock) do
    if :sys.get_state(clock.provider).timeline.output do
      advance_output(TestDuplexClock.advance_frame!(clock))
    end
  end

  defp finish(sink, expected) do
    duration = duration_ms(sink, 0)
    assert duration > 0
    :ok = TestAudioOutputSink.playback_progress(sink, duration, duration)
    :ok = TestAudioOutputSink.playback_completed(sink)
    assert_receive {:vxpipe_event, %TextOutput{text: ^expected, will_be_spoken: true}}, 1_000
    assert_receive {:vxpipe_event, %AgentTurnCompleted{}}, 1_000
  end

  defp duration_ms(sink, bytes) do
    receive do
      {:test_audio_output, ^sink, %{audio_scope: :private}} ->
        duration_ms(sink, bytes)

      {:test_audio_output, ^sink, frame} ->
        duration_ms(sink, bytes + byte_size(frame.payload))
    after
      0 -> div(bytes * 1_000, 16_000 * 2)
    end
  end

  defp attach_command(plan, room, caller) do
    {:ok, command} =
      AttachConnection.new(
        tenant_id: plan.tenant_id,
        actor_id: plan.actor_id,
        room_id: plan.room_id,
        incarnation_id: room.incarnation_id,
        participant_id: caller.participant_id,
        connection_id: "sts-connection-#{System.unique_integer([:positive])}",
        deadline: DateTime.add(DateTime.utc_now(), 5, :second)
      )

    command
  end

  defp compile_plan(model, seconds, bursts?, account?, mode) do
    settings = %{timeout_seconds: seconds, retry_mode: mode}
    settings = if account? == true, do: Map.merge(settings, Account.settings()), else: settings

    tools =
      if account?,
        do: Map.merge(Voice.tools(settings), Account.binding()),
        else: Voice.tools(settings)

    options = if bursts?, do: %{unit_duration_ms: 150}, else: %{unit_duration_ms: 60}

    source = %{
      schema_version: FlowDefinition.schema_version(),
      wait_sounds: %{call_setup: nil},
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      defaults: %{model_type: "speech_to_speech", capabilities: %{}},
      call_variables: %{sections: Voice.sections()},
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "assistant" => %{
          type: "agent",
          prompt: "Reply using Morse speech.",
          first_message: %{mode: "wait_for_input"},
          tools: tools,
          variable_permissions: %{"crm" => ["read"]},
          transfers: [],
          capabilities: %{
            speech_to_speech: %{provider: "morse", model: model, options: options}
          }
        }
      }
    }

    assert {:ok, spec} = FlowDefinition.new(source, resource_id: "sts-room", revision: 1)

    assert {:ok, invocation} =
             CallInvocation.new(
               %{flow: %{id: "sts-room", revision: 1}, transport: %{type: "web"}},
               tenant_id: "tenant-sts-room",
               actor_id: "actor-sts-room"
             )

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(spec, invocation, %{host_tools: Account.registry()})

    Voice.pin(plan, spec)
  end
end
