defmodule Vxpipe.CallEngine.DataRequest.LLMRoomTest do
  use ExUnit.Case, async: false
  alias Vxpipe.CallEngine.Event.AgentTurnCompleted
  alias Vxpipe.CallEngine.TestDataRequestVoice, as: Voice
  import Vxpipe.CallEngine.TestVoiceToolRoom

  setup tags do
    configure()

    options =
      if tags[:blocking] do
        Application.put_env(:vxpipe_call_engine, :blocking_tool_observer, self())
        on_exit(fn -> Application.delete_env(:vxpipe_call_engine, :blocking_tool_observer) end)

        [
          tools: %{"wait_for_test" => %{type: "host", tool: "wait_for_test"}},
          host_tools: %{"wait_for_test" => Vxpipe.CallEngine.TestBlockingTool}
        ]
      else
        [billing_transfer: true]
      end

    ctx = Voice.start(options)
    if tags[:unrequested], do: ctx, else: Voice.request(ctx)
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

  @tag blocking: true
  test "a running tool cannot strand the room after the response coordinator exits", ctx do
    alias Vxpipe.AgentRuntime.{ModelResponse, ToolCall}
    alias Vxpipe.CallEngine.{AgentActivationSupervisor, Event}
    coordinator = AgentActivationSupervisor.whereis_child(ctx.context.activation_id, :coordinator)
    assert {:ok, _} = Voice.respond(ctx)
    assert_receive {:test_agent_runtime_stream, provider, _}
    {:ok, call} = ToolCall.new(id: "blocked", name: "wait_for_test", arguments: %{})
    {:ok, response} = ModelResponse.new(text: "", tool_calls: [call])
    send(provider, {:test_agent_runtime_response, {:ok, response}})
    assert_receive {:test_blocking_tool_started, _}
    assert_receive {:vxpipe_event, %Event.ToolCallStarted{tool_call_id: "blocked"}}
    assert_receive {:vxpipe_event, %AgentTurnCompleted{}}
    assert map_size(:sys.get_state(ctx.authority).background_tool_calls) == 1
    Process.exit(coordinator, :kill)
    assert_receive {:vxpipe_event, %Event.ToolCallCancelled{tool_call_id: "blocked"}}, 1_000
    assert :sys.get_state(ctx.authority).background_tool_calls == %{}
    refute_received {:test_agent_runtime_stream, _, _}
  end

  test "an authorized callback cannot enter a replacement running the same call plan", ctx do
    alias Vxpipe.CallEngine
    alias Vxpipe.CallEngine.{CallVariables, TestCallStartup, TestTransferConnection}

    %{plan: plan, room: previous, principal: principal} = ctx
    assert {:ok, target} = CallEngine.data_request_target(principal.destination, ctx.id)
    assert target.incarnation_id == previous.incarnation_id
    assert target.participant_key == plan.entry_receiver

    assert {:ok, completion} =
             CallEngine.monitor_room_completion(
               plan.tenant_id,
               plan.room_id,
               previous.incarnation_id
             )

    assert :ok = CallEngine.hangup_call(plan.tenant_id, plan.room_id, previous.incarnation_id)
    assert_receive {:DOWN, ^completion, :process, _, _}, 2_000
    assert :ok = stop_supervised({TestTransferConnection, ctx.context.connection_id})

    assert {:ok, room} = TestCallStartup.start_call(plan)
    assert room.room_id == previous.room_id
    refute room.incarnation_id == previous.incarnation_id
    connection = ctx.context.connection_id

    assert {:ok, _} =
             TestCallStartup.attach_caller(plan, room, ctx.sink, connection_id: connection)

    TestCallStartup.await_ready(plan.room_id, ctx.sink)
    fresh = Voice.context(plan, room, ctx.caller, connection) |> Voice.request()
    assert fresh.context.agent_participant_id == target.participant_id
    assert fresh.context.activation_id == target.activation_id
    refute fresh.context.attachment == ctx.context.attachment
    refute fresh.id == ctx.id

    assert {:error, :not_found} = CallEngine.data_request_target(principal.destination, ctx.id)
    assert {:error, :expired} = Voice.respond(ctx)
    assert {:error, :expired} = Voice.respond(%{ctx | id: fresh.id})
    assert %{"crm" => %{"found" => nil}} = CallVariables.briefing_values(fresh.writer)
    refute_received {:test_agent_runtime_stream, _, _}

    assert {:ok, %{global_revision: 1, event_id: event}} = Voice.respond(fresh)
    assert_receive {:test_agent_runtime_stream, model, input}, 1_000
    assert_response(input, fresh, event)
    reply(model, :listener, nil)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{}}
    refute_received {:test_agent_runtime_stream, _, _}
  end

  test "an idle agent receives the committed response exactly once without an invented caller turn",
       ctx do
    assert {:ok, %{queued_at: nil, event_id: event}} = Voice.respond(ctx)
    assert_receive {:test_agent_runtime_stream, provider, request}, 1_000
    assert_response(request, ctx, event)
    assert {:ok, %{queued_at: %DateTime{}} = queued} = Voice.respond(ctx)
    assert {:ok, ^queued} = Voice.respond(ctx)
    reply(provider, :listener, nil)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{}}
    refute_received {:test_agent_runtime_stream, _, _}
  end

  test "the response waits for current speech to settle and resumes once", ctx do
    submit(ctx.room, ctx.caller, "Please check", "talking")
    assert_receive {:test_agent_runtime_stream, provider, _}
    reply(provider, :speaker, "Let me check.")
    assert_receive {:test_tts_control, _, speak}
    assert JSON.decode!(speak)["text"] == "Let me check."
    begin_playback(ctx.voice, ctx.sink, "check", "talking")
    assert {:ok, %{queued_at: nil, event_id: event} = pending} = Voice.respond(ctx)
    _ = :sys.get_state(ctx.authority)
    assert {:ok, ^pending} = Voice.respond(ctx)
    refute_received {:test_agent_runtime_stream, _, _}
    release_playback(ctx.sink)
    assert_receive {:test_agent_runtime_stream, continuation, request}, 1_000
    assert_response(request, ctx, event)
    reply(continuation, :speaker, "I have the result.")
    assert_receive {:test_tts_control, _, speech}
    assert JSON.decode!(speech)["text"] == "I have the result."
    settle(ctx.voice, ctx.sink, "response", request.correlation.tool_context.correlation_id)
    assert {:ok, %{queued_at: %DateTime{}}} = Voice.respond(ctx)
    refute_received {:test_agent_runtime_stream, _, _}
  end

  for reserved? <- [true, false] do
    @reserved reserved?
    test "an unavailable request supervisor defers delivery with reservation present=#{@reserved}",
         ctx do
      alias Vxpipe.CallEngine.AgentActivationSupervisor
      activation = ctx.context.activation_id
      coordinator = AgentActivationSupervisor.child_ref(activation, :coordinator)
      requests = :sys.get_state(coordinator).request_supervisor
      missing = AgentActivationSupervisor.child_ref("missing", :request_supervisor)

      :sys.replace_state(coordinator, &%{&1 | request_supervisor: missing})
      :ok = :sys.suspend(coordinator)

      try do
        assert {:ok, %{event_id: event}} = Voice.respond(ctx)
        [reserved] = Map.values(:sys.get_state(ctx.authority).agent_turns)

        unless @reserved do
          # A caller interruption can retire the reserved turn before the
          # coordinator reports that it could not start a model request.
          :sys.replace_state(ctx.authority, &%{&1 | agent_turns: %{}})
        end

        :ok = :sys.resume(coordinator)
        :sys.replace_state(coordinator, &%{&1 | request_supervisor: requests})
        assert_receive {:test_agent_runtime_stream, provider, request}, 1_500
        assert_response(request, ctx, event)
        refute request.correlation.tool_context.correlation_id == reserved.command.correlation_id
        reply(provider, :listener, nil)
        assert_receive {:vxpipe_event, %AgentTurnCompleted{}}
        assert :sys.get_state(ctx.authority).agent_turns == %{}
        refute_received {:test_agent_runtime_stream, _, _}
      after
        :sys.resume(coordinator)
      end
    end
  end

  for phase <- [:before_dispatch, :during_inference, :during_playback] do
    @phase phase
    test "coordinator loss #{@phase} releases the data turn without replay", ctx do
      alias Vxpipe.CallEngine.AgentActivationSupervisor

      coordinator =
        AgentActivationSupervisor.whereis_child(ctx.context.activation_id, :coordinator)

      observer = self()

      signal = fn token, event, _ ->
        case event do
          {:in, {:DOWN, _, :process, ^coordinator, _}} -> send(observer, {:lost, token})
          _ -> :ok
        end

        token
      end

      ref = make_ref()
      :ok = :sys.install(ctx.authority, {signal, ref})
      if @phase == :before_dispatch, do: :ok = :sys.suspend(coordinator)

      try do
        assert {:ok, _} = Voice.respond(ctx)

        if @phase != :before_dispatch do
          assert_receive {:test_agent_runtime_stream, provider, request}
          _ = :sys.get_state(coordinator)

          if @phase == :during_playback do
            reply(provider, :speaker, "I have your result.")
            assert_receive {:test_tts_control, _, _}

            begin_playback(
              ctx.voice,
              ctx.sink,
              "result",
              request.correlation.tool_context.correlation_id
            )
          end
        end

        assert map_size(:sys.get_state(ctx.authority).agent_turns) == 1
      after
        Process.exit(coordinator, :kill)
      end

      assert_receive {:lost, ^ref}, 1_000

      if @phase == :during_playback do
        assert_receive {:test_audio_output_interrupt, _, _, _}, 1_000
      end

      assert :sys.get_state(ctx.authority).agent_turns == %{}
      refute_received {:test_agent_runtime_stream, _, _}
    end
  end

  test "a slow writer leaves the room responsive and retries with backoff", ctx do
    submit(ctx.room, ctx.caller, "Checking", "checking")
    assert_receive {:test_agent_runtime_stream, provider, _}
    assert {:ok, _} = Voice.respond(ctx)
    assert [_] = :sys.get_state(ctx.authority).data_events
    :ok = :sys.suspend(ctx.writer)

    try do
      reply(provider, :listener, nil)
      assert_receive {:vxpipe_event, %AgentTurnCompleted{}}
      timer = :sys.get_state(ctx.authority).data_event_timer
      send(ctx.authority, {:timeout, timer, :data_request_delivery})
      assert [%{delay: delay}] = :sys.get_state(ctx.authority, 600).data_events
      assert delay > 75
    after
      :ok = :sys.resume(ctx.writer)
    end

    assert_receive {:test_agent_runtime_stream, continuation, _}, 2_000
    reply(continuation, :listener, nil)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{}}
    refute_received {:test_agent_runtime_stream, _, _}
  end

  test "delayed coordinator startup cannot lose the turn or resurrect it on retry", ctx do
    alias Vxpipe.CallEngine.AgentActivationSupervisor
    activation = ctx.context.activation_id
    requests = AgentActivationSupervisor.child_ref(activation, :request_supervisor)
    coordinator = AgentActivationSupervisor.child_ref(activation, :coordinator)
    observer = self()

    callback = fn token, event, _ ->
      case event do
        {:in, {:"$gen_cast", {:data_event, _, _}}} ->
          send(observer, {:dispatching, token})

        _ ->
          :ok
      end

      token
    end

    ref = make_ref()
    :ok = :sys.install(coordinator, {callback, ref})
    :ok = :sys.suspend(requests)

    try do
      assert {:ok, _} = Voice.respond(ctx)
      assert_receive {:dispatching, ^ref}, 1_000
      # The room owns the turn before model startup can block.
      assert map_size(:sys.get_state(ctx.authority, 2_500).agent_turns) == 1
    after
      :ok = :sys.resume(requests)
    end

    assert_receive {:test_agent_runtime_stream, provider, _}, 1_000
    reply(provider, :listener, nil)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{}}, 1_000
    state = :sys.get_state(ctx.authority)
    assert state.data_events == []
    assert state.agent_turns == %{}
    refute_received {:test_agent_runtime_stream, _, _}
  end

  test "caller input arriving during model startup interrupts the pending response", ctx do
    alias Vxpipe.CallEngine.AgentActivationSupervisor
    requests = AgentActivationSupervisor.child_ref(ctx.context.activation_id, :request_supervisor)
    observer = self()

    signal = fn token, event, _ ->
      case event do
        {:in, {:"$gen_call", _, {:send_text, _}}} -> send(observer, {:caller, token})
        _ -> :ok
      end

      token
    end

    ref = make_ref()
    :ok = :sys.install(ctx.authority, {signal, ref})
    :ok = :sys.suspend(requests)

    task =
      try do
        assert {:ok, _} = Voice.respond(ctx)
        _ = :sys.get_state(ctx.authority, 2_500)
        pending = Task.async(fn -> submit(ctx.room, ctx.caller, "Next question", "new-input") end)
        assert_receive {:caller, ^ref}, 1_000
        pending
      after
        :ok = :sys.resume(requests)
      end

    Task.await(task)
    assert_receive {:vxpipe_event, %Vxpipe.CallEngine.Event.AgentTurnInterrupted{}}, 1_000

    assert_receive {:test_agent_runtime_stream, provider,
                    %{correlation: %{tool_context: %{correlation_id: "new-input"}}}},
                   1_000

    reply(provider, :listener, nil)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: "new-input"}}
    assert :sys.get_state(ctx.authority).agent_turns == %{}
  end

  for phase <- [:generating, :playing] do
    @tag phase: phase
    test "an interruption while #{phase} carries the admitted data event forward exactly once",
         ctx do
      assert {:ok, _} = Voice.respond(ctx)
      assert_receive {:test_agent_runtime_stream, provider, request}, 1_000
      correlation = request.correlation.tool_context.correlation_id

      if ctx.phase == :playing do
        reply(provider, :speaker, "Let me tell you about the result.")
        assert_receive {:test_tts_control, _, _}
        begin_playback(ctx.voice, ctx.sink, "result", correlation)
      end

      submit(ctx.room, ctx.caller, "Another question", "new-turn")

      assert_receive {:vxpipe_event,
                      %Vxpipe.CallEngine.Event.AgentTurnInterrupted{correlation_id: ^correlation}},
                     1_000

      assert_receive {:test_agent_runtime_stream, response, followup}, 1_000
      assert List.last(followup.messages).origin == :caller

      assert Enum.count(
               followup.messages,
               &(&1.origin == :engine and &1.content =~ "call_variables_updated")
             ) == 1

      assert {:ok, %{queued_at: %DateTime{}}} = Voice.respond(ctx)
      reply(response, :listener, nil)
      assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: "new-turn"}}
      refute_received {:test_agent_runtime_stream, _, _}
    end
  end

  @tag :unrequested
  test "handoff releases the original caller input without discarding the request window", ctx do
    transfer(ctx, fn ->
      assert {:dispatch, attempt} = Vxpipe.CallEngine.RoomAuthority.DataWait.request(ctx.context)
      send(self(), {:original_request, attempt.id})
    end)

    assert_received {:original_request, id}
    state = :sys.get_state(ctx.authority)
    assert state.data_wait == nil
    assert Map.has_key?(state.data_deadlines, id)

    assert {:ok, %{failure_reason: :participant_unavailable}} =
             Voice.respond(Map.put(ctx, :id, id))
  end

  test "a transfer before the callback fails the write and leaves the destination silent", ctx do
    transfer(ctx, fn -> :ok end)
    original = Vxpipe.CallEngine.CallVariables.briefing_values(ctx.writer)

    assert {:ok, %{failure_reason: :participant_unavailable, failed_at: %DateTime{}} = failure} =
             Voice.respond(ctx)

    assert {:ok, ^failure} = Voice.respond(ctx)
    assert Vxpipe.CallEngine.CallVariables.briefing_values(ctx.writer) == original
    assert :sys.get_state(ctx.authority).data_events == []
    assert_no_response_after_transfer(ctx)
  end

  test "handoff after commit withdraws a busy response and never routes it to the successor",
       ctx do
    transfer(ctx, fn ->
      assert {:ok, %{queued_at: nil, superseded_at: nil}} = Voice.respond(ctx)
      assert [_] = :sys.get_state(ctx.authority).data_events
    end)

    if timer = :sys.get_state(ctx.authority).data_event_timer do
      send(ctx.authority, {:timeout, timer, :data_request_delivery})
    end

    assert :sys.get_state(ctx.authority).data_events == []

    assert {:ok, %{global_revision: 1, queued_at: nil, superseded_at: %DateTime{}}} =
             Voice.respond(ctx)

    assert %{"crm" => %{"found" => true}} =
             Vxpipe.CallEngine.CallVariables.briefing_values(ctx.writer)

    assert_no_response_after_transfer(ctx)
  end

  test "transfer after acceptance preserves the first queue timestamp", ctx do
    assert {:ok, _} = Voice.respond(ctx)
    assert_receive {:test_agent_runtime_stream, provider, _}
    reply(provider, :listener, nil)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{}}
    assert {:ok, %{queued_at: %DateTime{}} = accepted} = Voice.respond(ctx)
    transfer(ctx, fn -> :ok end)
    assert {:ok, ^accepted} = Voice.respond(ctx)
    assert_no_response_after_transfer(ctx, 1)
  end

  defp assert_no_response_after_transfer(ctx, previous \\ 0) do
    # The source may have started its ordinary transfer acknowledgement
    # before retirement. Only that completion is allowed.
    receive do
      {:test_agent_runtime_stream, _, request} ->
        assert request.correlation.tool_context.agent_participant_id ==
                 ctx.context.agent_participant_id

        message = List.last(request.messages)
        assert message.origin == :engine
        assert message.content =~ "tool_invocation_completion"
        assert message.content =~ ~s("invocation_id":"transfer")
        assert Enum.count(request.messages, &String.contains?(&1.content, ctx.id)) == previous
        assert_no_response_after_transfer(ctx, previous)
    after
      0 -> :ok
    end
  end

  defp transfer(ctx, before_transfer) do
    alias Vxpipe.AgentRuntime.{ModelResponse, ToolCall}
    alias Vxpipe.CallEngine.Event.ToolCallCompleted

    supervisor =
      :sys.get_state(ctx.authority).participant_supervisors[ctx.context.agent_participant_id]

    monitor = Process.monitor(GenServer.whereis(supervisor))
    submit(ctx.room, ctx.caller, "Connect me to billing", "transfer")
    assert_receive {:test_agent_runtime_stream, provider, _}
    before_transfer.()

    {:ok, call} =
      ToolCall.new(id: "transfer", name: "transfer", arguments: %{"destination" => "billing"})

    {:ok, response} = ModelResponse.new(text: "", tool_calls: [call])
    send(provider, {:test_agent_runtime_response, {:ok, response}})

    assert_receive {:vxpipe_event,
                    %ToolCallCompleted{
                      tool_call_id: "transfer",
                      result: %{"status" => "completed"}
                    }},
                   2_000

    assert_receive {:DOWN, ^monitor, :process, _, _}, 2_000
  end

  defp assert_response(request, ctx, event) do
    latest = List.last(request.messages)
    assert latest.origin == :engine
    assert request.correlation.tool_context.request_origin == :engine
    assert request.correlation.tool_context.attachment == ctx.context.attachment

    assert JSON.decode!(latest.content) == %{
             "type" => "platform_event",
             "agent_mode" => "listener",
             "event" => "call_variables_updated",
             "data" => %{
               "event_id" => event,
               "request_id" => ctx.id,
               "success" => true,
               "global_revision" => 1,
               "changes" => Map.take(ctx.values, ["crm"])
             }
           }

    refute inspect(request.messages) =~ "restricted-data"
  end
end
