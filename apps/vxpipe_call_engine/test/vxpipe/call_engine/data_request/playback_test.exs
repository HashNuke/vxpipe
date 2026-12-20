defmodule Vxpipe.CallEngine.DataRequest.PlaybackTest do
  use ExUnit.Case, async: false
  alias Vxpipe.AgentRuntime.{ModelResponse, ToolCall}

  alias Vxpipe.CallEngine.Event.{
    AgentTurnCompleted,
    AgentTurnFailed,
    ParticipantTurnStarted,
    ToolCallCompleted
  }

  alias Vxpipe.CallEngine.{TestAudioOutputSink, TestLookupAction}
  alias Vxpipe.CallEngine.TestDataRequestVoice, as: Voice
  alias Vxpipe.CallEngine.RoomAuthority.DataWait
  import Vxpipe.CallEngine.TestVoiceToolRoom

  setup tags do
    configure()
    Vxpipe.CallEngine.TestDataRequestHTTP.configure()

    if tags[:overlap] do
      Application.put_env(:vxpipe_call_engine, :blocking_tool_observer, self())
      on_exit(fn -> Application.delete_env(:vxpipe_call_engine, :blocking_tool_observer) end)
    end

    Voice.start(
      speech_to_text: tags[:recognizer] || %{provider: "morse", model: "morse"},
      first_message: tags[:first_message] || "wait_for_input",
      billing_transfer: tags[:transfer] || false,
      wait_sounds: if(tags[:silent], do: nil, else: %{call_setup: nil}),
      settings: %{timeout_seconds: tags[:seconds] || 120, evidence_sections: ["crm"]},
      tools: %{
        "end_call" => %{type: "platform", tool: "hangup"},
        "lookup_test" => %{type: "host", tool: "lookup_test"},
        "wait_for_test" => %{
          type: "host",
          tool: "wait_for_test",
          conversation_mode: "non_blocking"
        }
      },
      host_tools: %{
        "lookup_test" => TestLookupAction,
        "wait_for_test" => Vxpipe.CallEngine.TestBlockingTool
      }
    )
  end

  test "the wait loops on the caller's private output only once announcement playback completes",
       ctx do
    {ctx, turn} = announce(ctx, initiate(ctx), "first", false)
    refute_received {:test_audio_output, _, %{audio_scope: :private}}
    release_playback(ctx.sink)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^turn}}
    {player, audio} = playing(ctx)
    monitor = Process.monitor(player)
    assert {:ok, :requested} = DataWait.request(%{ctx.context | tool_call_id: "first"})
    assert_receive {:test_audio_output, _, %{reply_to: ^player, correlation_id: ^audio}}

    :ok = TestAudioOutputSink.defer_interrupt(ctx.sink, true)
    assert {:ok, %{queued_at: nil} = pending} = Voice.respond(ctx)
    assert_receive {:test_audio_output_interrupt, _, ^audio, _}, 1_000
    assert {:ok, ^pending} = Voice.respond(ctx)
    refute_received {:test_agent_runtime_stream, _, _}
    :ok = TestAudioOutputSink.complete_interrupt(ctx.sink)
    assert_receive {:DOWN, ^monitor, :process, ^player, :normal}, 1_000
    assert_resume(ctx, "call_variables_updated")
  end

  @tag overlap: true, first_message: "generated"
  test "a late background completion cannot send speech into the private wait sound", ctx do
    {ctx, audio, late, result} = background_during_wait(ctx)
    reply(late, :speaker, "Another update.")
    turn = result.correlation.tool_context.correlation_id
    refute_receive {:test_tts_control, _, _}, 150
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^turn}}, 1_000
    finish_wait(ctx, audio)
  end

  for {name, args} <- [
        {"end_call", %{"announcement" => "Goodbye."}},
        {"transfer", %{"destination" => "billing", "announcement" => "Transferring."}}
      ] do
    @tag overlap: true, first_message: "generated", transfer: true
    test "an announced #{name} cannot compete with the lookup's private player", ctx do
      {ctx, audio, late, result} = background_during_wait(ctx)
      assert Enum.any?(result.tools, &(&1.name == unquote(name)))

      {:ok, action} =
        ToolCall.new(
          id: "late-action",
          name: unquote(name),
          arguments: unquote(Macro.escape(args))
        )

      {:ok, response} = ModelResponse.new(text: "", tool_calls: [action])
      send(late, {:test_agent_runtime_response, {:ok, response}})
      refute_receive {:test_tts_control, _, _}, 150
      assert_receive {:test_agent_runtime_stream, model, observation}, 1_500
      assert List.last(observation.messages).content =~ ~s("outcome":{"status":"failed"})
      reply(model, :listener, nil)
      id = observation.correlation.tool_context.correlation_id
      assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^id}}, 1_000
      refute_received {:test_tts_control, _, _}
      finish_wait(ctx, audio)
    end
  end

  @tag overlap: true, first_message: "generated"
  test "an announced hangup cannot queue behind a lookup cue that is still playing", ctx do
    {ctx, worker} = background_during_cue(ctx)
    send(worker, :release_test_tool)
    assert_receive {:test_agent_runtime_stream, late, _}, 1_000

    {:ok, action} =
      ToolCall.new(id: "late", name: "end_call", arguments: %{"announcement" => "Bye."})

    {:ok, response} = ModelResponse.new(text: "", tool_calls: [action])
    send(late, {:test_agent_runtime_response, {:ok, response}})

    assert_receive {:vxpipe_event, %Vxpipe.CallEngine.Event.ToolCallFailed{tool_call_id: "late"}},
                   1_000

    release_playback(ctx.sink)
    {_, audio} = playing(ctx)
    assert_receive {:test_agent_runtime_stream, model, observation}, 1_500
    reply(model, :listener, nil)
    id = observation.correlation.tool_context.correlation_id
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^id}}, 1_000
    refute_received {:test_tts_control, _, _}
    finish_wait(ctx, audio)
  end

  defp background_during_cue(ctx) do
    assert_receive {:test_agent_runtime_stream, provider, _}
    {:ok, other} = ToolCall.new(id: "other", name: "wait_for_test", arguments: %{})
    {:ok, response} = ModelResponse.new(text: "", tool_calls: [other])
    send(provider, {:test_agent_runtime_response, {:ok, response}})
    assert_receive {:test_blocking_tool_started, worker}, 1_000
    assert_receive {:vxpipe_event, %AgentTurnCompleted{}}, 1_000

    {ctx, _} = announce(ctx, initiate(ctx), "lookup", false)
    {ctx, worker}
  end

  defp background_during_wait(ctx) do
    {ctx, worker} = background_during_cue(ctx)
    release_playback(ctx.sink)
    {_, audio} = playing(ctx)

    send(worker, :release_test_tool)
    assert_receive {:test_agent_runtime_stream, late, result}, 1_000
    assert List.last(result.messages).content =~ "other"
    {ctx, audio, late, result}
  end

  defp finish_wait(ctx, audio) do
    assert_held(ctx)
    assert {:ok, _} = Voice.respond(ctx)
    assert_receive {:test_audio_output_interrupt, _, ^audio, _}, 1_000
    assert_resume(ctx, "call_variables_updated")
  end

  @tag transfer: :keypad
  test "a keypad transfer retires the wait sound and the next agent cannot inherit its decision",
       ctx do
    {ctx, _} = announce(ctx, initiate(ctx), "first", false)
    release_playback(ctx.sink)
    {player, audio} = playing(ctx)
    monitor = Process.monitor(player)

    supervisor =
      :sys.get_state(ctx.authority).participant_supervisors[ctx.context.agent_participant_id]

    owner = Process.monitor(GenServer.whereis(supervisor))

    assert {:ok, :started} =
             Vxpipe.CallEngine.TestTransferConnection.run(ctx.context, fn ->
               Vxpipe.CallEngine.keypad_input(
                 ctx.room.tenant_id,
                 ctx.room.room_id,
                 ctx.room.incarnation_id,
                 ctx.caller.participant_id,
                 "6",
                 %{source: :media_stream, event_id: "lookup:transfer"}
               )
             end)

    assert_receive {:test_audio_output_interrupt, _, ^audio, _}, 1_000
    assert_receive {:DOWN, ^monitor, :process, ^player, :normal}, 1_000
    assert_receive {:DOWN, ^owner, :process, _, _}, 2_000
    state = :sys.get_state(ctx.authority)
    assert state.data_wait == nil
    assert state.data_playback == nil
    assert {:ok, %{failure_reason: :participant_unavailable}} = Voice.respond(ctx)
    refute_received {:test_agent_runtime_stream, _, _}
  end

  test "an explicit rejection ends the music before the failure reaches the agent", ctx do
    {ctx, _} = announce(ctx, initiate(ctx), "first", false)
    release_playback(ctx.sink)
    {player, audio} = playing(ctx)
    monitor = Process.monitor(player)
    rejected = put_in(ctx.values["crm"]["found"], false)
    assert {:ok, %{queued_at: nil}} = Voice.respond(rejected)
    assert_receive {:test_audio_output_interrupt, _, ^audio, _}, 1_000
    assert_receive {:DOWN, ^monitor, :process, ^player, :normal}, 1_000
    assert %{"success" => false} = assert_resume(ctx, "call_variables_updated")
  end

  test "a silent agent completion never starts music", ctx do
    {speaker, request} = invoke(initiate(ctx), "first", false)
    reply(speaker, :listener, nil)
    id = request.correlation.tool_context.correlation_id
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^id}}
    state = :sys.get_state(ctx.authority)
    assert state.data_playback == nil
    refute_receive {:test_audio_output, _, %{audio_scope: :private}}, 150
    assert state.data_wait != nil
  end

  test "a slow player supervisor cannot block a callback or start stale music", ctx do
    {ctx, turn} = announce(ctx, initiate(ctx), "first", false)

    supervisor =
      GenServer.whereis(
        Vxpipe.CallEngine.ProcessNames.name({:capability_supervisor, ctx.room.incarnation_id})
      )

    :sys.suspend(supervisor)

    try do
      release_playback(ctx.sink)
      assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^turn}}
      assert :sys.get_state(ctx.authority, 250).data_wait.id == ctx.id
      assert {:ok, _} = Voice.respond(ctx)
    after
      :sys.resume(supervisor)
    end

    assert_resume(ctx, "call_variables_updated")
    refute_receive {:test_audio_output, _, %{audio_scope: :private}}, 150
  end

  test "withdrawing a response during the announcement preserves the wait sound", ctx do
    {ctx, _} = announce(ctx, initiate(ctx), "first", false)
    assert {:ok, %{queued_at: nil}} = Voice.respond(ctx)
    withdraw(ctx)
    release_playback(ctx.sink)
    playing(ctx)
    refute_received {:test_agent_runtime_stream, _, _}
  end

  test "a withdrawn response superseding a delivery failure restores the audible wait", ctx do
    {ctx, _} = announce(ctx, initiate(ctx), "first", false)
    release_playback(ctx.sink)
    {_, audio} = playing(ctx)
    :ok = TestAudioOutputSink.defer_interrupt(ctx.sink, true)
    DataWait.failed(Map.fetch!(:sys.get_state(ctx.writer).requests.attempts, ctx.id))
    assert_receive {:test_audio_output_interrupt, _, ^audio, _}, 1_000
    assert {:ok, %{queued_at: nil}} = Voice.respond(ctx)
    withdraw(ctx)
    :ok = TestAudioOutputSink.complete_interrupt(ctx.sink)
    playing(ctx, audio)
    refute_received {:test_agent_runtime_stream, _, _}
  end

  test "a callback before tool completion cannot open the microphone for the pending cue", ctx do
    Process.register(self(), TestLookupAction)
    call(initiate(ctx), "earliest")
    assert_receive {:reserved, id, worker}, 1_000
    ctx = Map.put(ctx, :id, id)
    assert {:ok, %{queued_at: nil}} = Voice.respond(ctx)

    try do
      expire_grace(ctx)
      assert_held(ctx)
    after
      send(worker, :release)
    end

    {speaker, request} = completion("earliest", false)
    reply(speaker, :speaker, "Let me check.")
    assert_receive {:test_tts_control, _, _}
    begin_playback(ctx.voice, ctx.sink, "cue", request.correlation.tool_context.correlation_id)
    assert_held(ctx)
    release_playback(ctx.sink)
    assert_resume(ctx, "call_variables_updated")
    refute_received {:test_audio_output, _, %{audio_scope: :private}}
  end

  test "a late abandoned continuation cannot speak over the response", ctx do
    alias Vxpipe.CallEngine.AgentActivationSupervisor
    Process.register(self(), TestLookupAction)
    call(initiate(ctx), "earliest")
    assert_receive {:reserved, id, worker}, 1_000
    ctx = Map.put(ctx, :id, id)
    requests = AgentActivationSupervisor.child_ref(ctx.context.activation_id, :request_supervisor)
    coordinator = AgentActivationSupervisor.child_ref(ctx.context.activation_id, :coordinator)
    assert {:ok, _} = Voice.respond(ctx)
    # Let the initiating turn settle its own history before stalling only
    # the subsequent tool-result continuation.
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: "check"}}, 1_000
    :ok = :sys.suspend(requests)

    try do
      send(worker, :release)
      assert_receive {:vxpipe_event, %ToolCallCompleted{tool_call_id: "earliest"}}, 1_000
      expire_grace(ctx)
      assert :sys.get_state(ctx.authority).data_wait == nil
    after
      :ok = :sys.resume(requests)
    end

    assert_receive {:test_agent_runtime_stream, speaker, request}, 1_000
    _ = :sys.get_state(coordinator)
    assert List.last(request.messages).content =~ "requested"

    refute Enum.any?(:sys.get_state(ctx.authority).agent_turns, fn
             {_, %{command: %{tool_call_id: "earliest"}}} -> true
             _ -> false
           end)

    reply(speaker, :speaker, "Let me check.")
    assert_resume(ctx, "call_variables_updated")
    refute_received {:test_tts_control, _, _}
  end

  defp expire_grace(ctx) do
    # Advance only the grace deadline, without advancing the accepted attempt.
    state =
      :sys.replace_state(ctx.authority, fn state ->
        put_in(state.data_wait.cue.until, System.monotonic_time(:millisecond) - 1)
      end)

    timer = state.data_event_timer
    send(ctx.authority, {:timeout, timer, :data_request_delivery})
    _ = :sys.get_state(ctx.authority)
  end

  @tag recognizer: true
  test "audio ending during coordinator loss cannot block a committed response", ctx do
    assert_receive {:test_stt_transport_started, stt, _}
    _provider = initiate(ctx)
    assert {:dispatch, attempt} = DataWait.request(ctx.context)
    ctx = Map.put(ctx, :id, attempt.id)
    assert {:ok, %{queued_at: nil}} = Voice.respond(ctx)
    assert :sys.get_state(ctx.authority).data_wait == nil

    # The lookup has returned but the prior turn has not settled. Caller
    # audio can now start while the response waits for an idle boundary.
    refuse_audio_during_restart(ctx, stt, :inactive)
    assert_resume(ctx, "call_variables_updated")
    assert {:ok, %{queued_at: %DateTime{}, global_revision: 1}} = Voice.respond(ctx)
  end

  @tag recognizer: true
  test "a refused audio turn restores the ordinary idle timer without a pending response", ctx do
    assert_receive {:test_stt_transport_started, stt, _}
    refuse_audio_during_restart(ctx, stt, :armed)
  end

  defp refuse_audio_during_restart(ctx, stt, expected_idle) do
    turn(stt, "StartOfTurn", 1, "Hello")

    assert_receive {:vxpipe_event,
                    %ParticipantTurnStarted{modality: :audio, command_id: command}},
                   1_000

    during_restart(ctx, fn ->
      turn(stt, "EndOfTurn", 2, "Hello")

      assert_receive {:vxpipe_event,
                      %AgentTurnFailed{command_id: ^command, reason: :provider_unavailable}},
                     1_000

      state = :sys.get_state(ctx.authority)
      assert state.agent_turns == %{}
      assert :sys.get_state(state.call_lifecycle).idle == expected_idle
      refute_received {:vxpipe_event, %AgentTurnFailed{command_id: ^command}}
      refute_received {:test_agent_runtime_stream, _, _}
    end)
  end

  test "a coordinator lost before the initiating turn completes cannot block the response", ctx do
    recover_initiating_turn(ctx, initiate(ctx))
  end

  @tag first_message: "generated"
  test "a generated greeting lost during dispatch cannot block the response", ctx do
    assert_receive {:test_agent_runtime_stream, provider, _request}
    assert :sys.get_state(ctx.authority).first_message.status == :started
    recover_initiating_turn(ctx, provider)
    assert :sys.get_state(ctx.authority).first_message.status == :completed
  end

  @tag first_message: "generated"
  test "a caller queued behind a lost greeting cannot strand the lookup", ctx do
    assert_receive {:test_agent_runtime_stream, provider, _request}
    queued = submit(ctx.room, ctx.caller, "Hello", "queued")
    assert [_] = :sys.get_state(ctx.authority).first_message.pending_commands
    recover_initiating_turn(ctx, provider, queued)
  end

  defp recover_initiating_turn(ctx, provider, queued \\ nil) do
    alias Vxpipe.CallEngine.AgentActivationSupervisor
    coordinator = AgentActivationSupervisor.whereis_child(ctx.context.activation_id, :coordinator)
    :ok = :sys.suspend(coordinator)

    try do
      call(provider, "first")
      assert_receive {:registered, worker, attempt}, 1_000
      ctx = Map.put(ctx, :id, attempt.id)
      send(worker, :registered)
      assert_receive {:sent, ^worker, _body}, 1_000
      send(worker, {:ack, 202})
      assert {:ok, %{queued_at: nil}} = Voice.respond(ctx)
      state = :sys.get_state(ctx.authority)
      assert %{command: nil, source: source} = state.data_wait.cue
      assert Enum.any?(state.agent_turns, fn {_, turn} -> turn.command.id == source end)
      assert map_size(state.agent_turns) == if(queued, do: 2, else: 1)

      during_restart(ctx, fn ->
        if queued do
          id = queued.id

          assert_receive {:vxpipe_event,
                          %AgentTurnFailed{command_id: ^id, reason: :provider_unavailable}},
                         1_000

          assert :sys.get_state(ctx.authority).agent_turns == %{}
        end

        refute_received {:test_agent_runtime_stream, _, _}
      end)

      assert_resume(ctx, "call_variables_updated")
      assert {:ok, %{queued_at: %DateTime{}, global_revision: 1}} = Voice.respond(ctx)
      assert :sys.get_state(ctx.authority).agent_turns == %{}
    after
      # A failed assertion before during_restart must also retire the suspended coordinator.
      Process.exit(coordinator, :kill)
    end
  end

  test "a lost announcement coordinator cannot strand the wait or orphan a turn", ctx do
    alias Vxpipe.CallEngine.AgentActivationSupervisor
    coordinator = AgentActivationSupervisor.whereis_child(ctx.context.activation_id, :coordinator)
    {_, _} = invoke(initiate(ctx), "first", false)
    _ = :sys.get_state(coordinator)
    state = :sys.get_state(ctx.authority)
    assert map_size(state.agent_turns) == 1
    ctx = Map.put(ctx, :id, state.data_wait.id)
    assert {:ok, _} = Voice.respond(ctx)

    during_restart(ctx, fn ->
      timer = :sys.get_state(ctx.authority).data_event_timer
      send(ctx.authority, {:timeout, timer, :data_request_delivery})
      assert [_] = :sys.get_state(ctx.authority).data_events
    end)

    assert_resume(ctx, "call_variables_updated")
    assert :sys.get_state(ctx.authority).data_wait == nil
    assert :sys.get_state(ctx.authority).agent_turns == %{}
    refute_received {:test_audio_output, _, %{audio_scope: :private}}
  end

  test "a response arriving while the coordinator restarts waits for delivery", ctx do
    {_, _} = invoke(initiate(ctx), "first", false)
    ctx = Map.put(ctx, :id, :sys.get_state(ctx.authority).data_wait.id)

    during_restart(ctx, fn ->
      assert_held(ctx)
      assert {:error, :forbidden} = DataWait.request(ctx.context)

      assert {:ok, %{committed_at: %DateTime{}, queued_at: nil, success: true} = pending} =
               Voice.respond(ctx)

      # Unlike a retired activation, a restarting coordinator may stay unavailable
      # for more than one retry interval without withdrawing a committed update.
      for _ <- 1..6 do
        timer = :sys.get_state(ctx.authority).data_event_timer
        assert is_reference(timer)
        send(ctx.authority, {:timeout, timer, :data_request_delivery})
      end

      assert {:ok, ^pending} = Voice.respond(ctx)
      refute_received {:test_agent_runtime_stream, _, _}
    end)

    assert_resume(ctx, "call_variables_updated")
    assert {:ok, %{queued_at: %DateTime{}, global_revision: 1}} = Voice.respond(ctx)
  end

  @tag seconds: 1
  test "a timeout during coordinator recovery still offers the original retry", ctx do
    {ctx, _} = announce(ctx, initiate(ctx), "first", false)
    release_playback(ctx.sink)
    {_, audio} = playing(ctx)

    during_restart(ctx, fn ->
      assert_held(ctx)
      assert_receive {:test_audio_output_interrupt, _, ^audio, _}, 2_500
      refute_received {:test_agent_runtime_stream, _, _}
    end)

    assert %{"outcome" => "timeout", "retry_eligible" => true} =
             assert_resume(ctx, "data_request_status")
  end

  defp during_restart(ctx, fun) do
    alias Vxpipe.CallEngine.AgentActivationSupervisor
    coordinator = AgentActivationSupervisor.whereis_child(ctx.context.activation_id, :coordinator)

    supervisor =
      Vxpipe.CallEngine.ProcessNames.name(
        {:agent_activation, ctx.context.activation_id, :supervisor}
      )

    :ok = :sys.suspend(supervisor)

    try do
      ref = Process.monitor(coordinator)
      Process.exit(coordinator, :kill)
      assert_receive {:DOWN, ^ref, :process, ^coordinator, _}
      fun.()
    after
      :ok = :sys.resume(supervisor)
    end
  end

  defp withdraw(ctx) do
    api =
      Map.merge(ctx.principal, %{
        source: :api,
        principal_id: "key",
        outputs: %{"crm" => ["reference"]}
      })

    assert {:ok, _} =
             Vxpipe.CallEngine.patch_variables(api, "edit", %{
               "crm" => %{"reference" => "different"}
             })

    assert {:ok, %{superseded_at: %DateTime{}}} = Voice.respond(ctx)
  end

  test "a failed player cannot lift the wait or prevent the eventual decision", ctx do
    {ctx, _} = announce(ctx, initiate(ctx), "first", false)
    release_playback(ctx.sink)
    {player, _} = playing(ctx)
    monitor = Process.monitor(player)
    Process.exit(player, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^player, :killed}
    assert :sys.get_state(ctx.authority).data_wait.id == ctx.id
    assert {:ok, _} = Voice.respond(ctx)
    assert_resume(ctx, "call_variables_updated")
  end

  test "hangup retires private wait playback with the room", ctx do
    {ctx, _} = announce(ctx, initiate(ctx), "first", false)
    release_playback(ctx.sink)
    {player, _} = playing(ctx)
    monitor = Process.monitor(player)
    assert :ok = GenServer.call(ctx.authority, {:end_call, ctx.room.incarnation_id})
    assert_receive {:DOWN, ^monitor, :process, ^player, _}, 2_000
    refute_received {:test_agent_runtime_stream, _, _}
  end

  test "withdrawing a queued response returns to the same audible wait without another cue",
       ctx do
    {ctx, _} = announce(ctx, initiate(ctx), "first", false)
    release_playback(ctx.sink)
    {_, audio} = playing(ctx)
    deadline = :sys.get_state(ctx.authority).data_wait.deadline
    :ok = TestAudioOutputSink.defer_interrupt(ctx.sink, true)
    assert {:ok, %{queued_at: nil}} = Voice.respond(ctx)
    assert_receive {:test_audio_output_interrupt, _, ^audio, _}, 1_000

    withdraw(ctx)
    :ok = TestAudioOutputSink.complete_interrupt(ctx.sink)
    {_, _} = playing(ctx, audio)
    assert :sys.get_state(ctx.authority).data_wait.deadline == deadline
    refute_received {:test_agent_runtime_stream, _, _}
    refute_received {:test_tts_control, _, _}
  end

  @tag :silent
  test "explicit silence waits without starting a player", ctx do
    {ctx, turn} = announce(ctx, initiate(ctx), "first", false)
    release_playback(ctx.sink)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^turn}}
    assert :sys.get_state(ctx.authority).data_wait.id == ctx.id
    assert {:ok, _} = Voice.respond(ctx)
    assert_resume(ctx, "call_variables_updated")
    refute_received {:test_audio_output, _, %{audio_scope: :private}}
  end

  test "an early response skips music and cannot interrupt the current announcement", ctx do
    {ctx, _} = announce(ctx, initiate(ctx), "first", false)
    assert {:ok, %{queued_at: nil}} = Voice.respond(ctx)
    assert_held(ctx)
    refute_received {:test_agent_runtime_stream, _, _}
    release_playback(ctx.sink)
    assert_resume(ctx, "call_variables_updated")
    refute_received {:test_audio_output, _, %{audio_scope: :private}}
  end

  defp assert_held(ctx) do
    alias Vxpipe.CallEngine.Command.SendText

    {:ok, command} =
      SendText.new(
        tenant_id: ctx.room.tenant_id,
        actor_id: "actor-demo",
        room_id: ctx.room.room_id,
        incarnation_id: ctx.room.incarnation_id,
        participant_id: ctx.caller.participant_id,
        connection_id: "idle-human",
        correlation_id: "barge",
        content: "Still there?",
        deadline: DateTime.add(DateTime.utc_now(), 5, :second)
      )

    assert {:error, %{code: :conversation_held}} =
             Vxpipe.CallEngine.TestTransferConnection.send_text(command)
  end

  @tag seconds: 1
  test "expiry restores tools after a speech-only cue so the agent can choose a retry", ctx do
    {first, _} = announce(ctx, initiate(ctx), "first", false)
    release_playback(ctx.sink)
    {_, audio} = playing(first)
    assert_receive {:test_audio_output_interrupt, _, ^audio, _}, 2_500
    assert_receive {:test_agent_runtime_stream, provider, request}, 1_500
    assert %{"outcome" => "timeout", "retry_eligible" => true} = data(request, first.id)
    assert Enum.any?(request.tools, &(&1.name == "data_request"))
    {second, _} = announce(ctx, provider, "another", true)
    refute first.id == second.id
    release_playback(ctx.sink)
    {_, retry_audio} = playing(second, audio)
    refute audio == retry_audio
    assert_receive {:test_audio_output_interrupt, _, ^retry_audio, _}, 2_500

    assert %{"outcome" => "timeout", "retry_eligible" => false} =
             assert_resume(second, "data_request_status")
  end

  @tag seconds: 1
  test "the agent can finish a spoken retry notice before submitting a fresh request", ctx do
    {first, _} = begin_retry_notice(ctx)
    refute_receive {:test_agent_runtime_stream, _, _}, 1_100
    refute_received {:registered, _, _}
    release_playback(ctx.sink)

    assert_receive {:test_agent_runtime_stream, retry, followup}, 2_000
    assert JSON.decode!(List.last(followup.messages).content)["event"] == "idle_timeout"
    assert Enum.any?(followup.tools, &(&1.name == "data_request"))
    refute_received {:registered, _, _}
    {second, _} = announce(ctx, retry, "retry", true, "Checking again now.")
    refute first.id == second.id
    assert {:error, :expired} = Voice.respond(first)
    assert {:ok, %{queued_at: nil} = receipt} = Voice.respond(second)
    refute_received {:test_agent_runtime_stream, _, _}
    release_playback(ctx.sink)
    assert %{"success" => true} = assert_resume(second, "call_variables_updated")
    assert {:ok, settled} = Voice.respond(second)
    assert settled.event_id == receipt.event_id
    assert settled.queued_at
    refute_received {:test_tts_control, _, _}
    refute_received {:registered, _, _}
  end

  @tag seconds: 1
  test "caller input during the pause cancels the planned retry follow-up", ctx do
    {_, notice} = begin_retry_notice(ctx)
    release_playback(ctx.sink)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^notice}}
    assert %{phase: :quiet, token: token} = :sys.get_state(ctx.authority).idle_wait
    submit(ctx.room, ctx.caller, "Please don't try again.", "decline")
    assert_receive {:test_agent_runtime_stream, model, input}, 1_000
    assert JSON.decode!(List.last(input.messages).content)["message"] == "Please don't try again."
    assert Enum.any?(input.messages, &(&1.content =~ ~s("status":"cancelled")))
    reply(model, :listener, nil)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: "decline"}}
    send(ctx.authority, {:vxpipe_idle_wait_deadline, token, :quiet})
    assert :sys.get_state(ctx.authority).idle_wait == nil
    refute_receive {:test_agent_runtime_stream, _, _}, 100
    refute_received {:registered, _, _}
  end

  defp begin_retry_notice(ctx) do
    {first, _} = announce(ctx, initiate(ctx), "first", false)
    release_playback(ctx.sink)
    {_, audio} = playing(first)
    assert_receive {:test_audio_output_interrupt, _, ^audio, _}, 2_500
    assert_receive {:test_agent_runtime_stream, provider, request}, 1_500
    assert %{"outcome" => "timeout", "retry_eligible" => true} = data(request, first.id)
    assert {:error, :expired} = Voice.respond(first)

    # Waiting for the idle event puts actual caller playout before the second
    # dispatch. A mixed speech + data_request proposal would not order them.
    assert Enum.any?(request.tools, &(&1.name == "idle"))
    notice = "I haven't heard back yet, so I'll try once more."

    {:ok, idle} =
      ToolCall.new(id: "notice", name: "idle", arguments: %{"duration_seconds" => 1})

    {:ok, response} = ModelResponse.new(text: speaker_preamble(notice), tool_calls: [idle])
    send(provider, {:test_agent_runtime_response, {:ok, response}})
    assert_receive {:test_tts_control, _, speak}, 1_000
    assert JSON.decode!(speak)["text"] == notice
    turn = request.correlation.tool_context.correlation_id
    begin_playback(ctx.voice, ctx.sink, "notice", turn)
    {first, turn}
  end

  test "delivery failure stops the player and reports a separate outcome", ctx do
    {ctx, _} = announce(ctx, initiate(ctx), "denied", false)
    release_playback(ctx.sink)
    {_, audio} = playing(ctx)
    assert_received {:post_waiting, worker}
    send(worker, {:ack, 403})
    assert_receive {:test_audio_output_interrupt, _, ^audio, _}, 1_000
    assert %{"outcome" => "delivery_failed"} = assert_resume(ctx, "data_request_status")
  end

  defp initiate(ctx) do
    submit(ctx.room, ctx.caller, "Please check", "check")
    assert_receive {:test_agent_runtime_stream, provider, _}
    provider
  end

  defp invoke(provider, id, retry?) do
    call(provider, id)
    completion(id, retry?)
  end

  defp call(provider, id) do
    # Only the two pre-completion race tests need a host-controlled tool.
    name = if id == "earliest", do: "lookup_test", else: "data_request"
    {:ok, call} = ToolCall.new(id: id, name: name, arguments: %{})
    {:ok, response} = ModelResponse.new(text: "", tool_calls: [call])
    send(provider, {:test_agent_runtime_response, {:ok, response}})
  end

  defp completion(id, retry?) do
    assert_receive {:vxpipe_event,
                    %ToolCallCompleted{
                      tool_call_id: ^id,
                      result: %{"status" => "requested", "retry" => ^retry?}
                    }},
                   1_000

    if id != "earliest" do
      assert_receive {:registered, worker, attempt}, 1_000
      assert attempt.retry? == retry?
      send(worker, :registered)
      assert_receive {:sent, ^worker, body}, 1_000
      assert body["request_id"] == attempt.id
      assert body["caller"]["messages"] == ["Please check"]
      assert Map.keys(body["variables"]) == ["crm"]

      if id == "denied",
        do: send(self(), {:post_waiting, worker}),
        else: send(worker, {:ack, 202})
    end

    assert_receive {:test_agent_runtime_stream, speaker, request}, 1_000
    assert List.last(request.messages).content =~ "requested"
    if id != "earliest", do: assert(request.tools == [])
    {speaker, request}
  end

  defp announce(ctx, provider, id, retry?) do
    text = if retry?, do: "I'll try again.", else: "Let me check."
    announce(ctx, provider, id, retry?, text)
  end

  defp announce(ctx, provider, id, retry?, text) do
    {speaker, request} = invoke(provider, id, retry?)
    reply(speaker, :speaker, text)
    assert_receive {:test_tts_control, _, speak}
    assert JSON.decode!(speak)["text"] == text
    turn = request.correlation.tool_context.correlation_id
    begin_playback(ctx.voice, ctx.sink, id, turn)
    {Map.put(ctx, :id, :sys.get_state(ctx.authority).data_wait.id), turn}
  end

  defp playing(ctx, prior \\ nil) do
    sink = ctx.sink

    assert_receive {:test_audio_output, ^sink,
                    %{audio_scope: :private, reply_to: player, correlation_id: audio} = frame}
                   when audio != prior,
                   1_000

    assert frame.connection_id == ctx.context.connection_id
    assert frame.incarnation_id == ctx.room.incarnation_id
    assert frame.participant_id == ctx.caller.participant_id
    assert :sys.get_state(player).phase == :data_request
    {player, audio}
  end

  defp assert_resume(ctx, expected) do
    assert_receive {:test_agent_runtime_stream, provider, request}, 1_500
    assert JSON.decode!(List.last(request.messages).content)["event"] == expected
    reply(provider, :listener, nil)
    id = request.correlation.tool_context.correlation_id
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^id}}
    refute_received {:test_agent_runtime_stream, _, _}
    data(request, ctx.id)
  end

  defp data(request, id) do
    data = JSON.decode!(List.last(request.messages).content)["data"]
    assert data["request_id"] == id
    data
  end
end
