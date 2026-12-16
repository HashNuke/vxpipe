defmodule Vxpipe.CallEngine.DataRequest.InputWaitTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine.Event.{
    AgentTurnCompleted,
    AgentTurnInterrupted,
    ParticipantTranscription,
    ParticipantTurnStarted
  }

  alias Vxpipe.CallEngine.{TestDataRequestVoice, TestTransferConnection}
  alias Vxpipe.CallEngine.Command.SendText
  alias Vxpipe.CallEngine.RoomAuthority.DataWait
  import Vxpipe.CallEngine.TestVoiceToolRoom

  setup do
    configure()
    TestDataRequestVoice.start(speech_to_text: true)
  end

  test "the dispatch freezes only the accepted caller inputs in order", ctx do
    assert_receive {:test_stt_transport_started, stt, _}
    submit(ctx.room, ctx.caller, "My reference is C42", "identify")
    assert_receive {:test_agent_runtime_stream, provider, _}
    reply(provider, :listener, nil)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: "identify"}}
    turn(stt, "StartOfTurn", 1, "interim")
    turn(stt, "EndOfTurn", 2, "Please check")
    assert_receive {:test_agent_runtime_stream, _, _}
    assert {:dispatch, attempt} = DataWait.request(ctx.context)
    assert attempt.caller_messages == ["My reference is C42", "Please check"]
    refute inspect(attempt) =~ "C42"
    stored = Map.fetch!(:sys.get_state(ctx.writer).requests.attempts, attempt.id)
    assert stored.caller_messages == nil
    detach(ctx)
    assert :sys.get_state(ctx.authority).data_messages == %{}
  end

  test "an incomplete caller history rejects the export before spending the budget", ctx do
    fill_history(ctx)
    assert {:error, :caller_context_too_large} = DataWait.request(ctx.context)
    assert :sys.get_state(ctx.writer).requests.attempts == %{}
    assert :sys.get_state(ctx.authority).data_wait == nil
  end

  test "overflow cannot mask an existing receipt or a successful binding", ctx do
    assert {:dispatch, attempt} = DataWait.request(ctx.context)
    assert {:ok, _} = TestDataRequestVoice.respond(Map.put(ctx, :id, attempt.id))
    assert_receive {:test_agent_runtime_stream, provider, _}
    reply(provider, :listener, nil)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{}}
    fill_history(ctx)
    assert {:ok, :requested} = DataWait.request(ctx.context)
    assert {:ok, :succeeded} = DataWait.request(%{ctx.context | tool_call_id: "new"})
    assert map_size(:sys.get_state(ctx.writer).requests.attempts) == 1
  end

  defp fill_history(ctx) do
    for i <- 1..17 do
      id = "turn-#{i}"
      submit(ctx.room, ctx.caller, String.duplicate("a", 4_000), id)
      assert_receive {:test_agent_runtime_stream, provider, _}, 1_000
      reply(provider, :listener, nil)
      assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^id}}, 1_000
    end
  end

  test "an admitted message survives an interruption before the room observes admission", ctx do
    alias Vxpipe.CallEngine.AgentActivationSupervisor
    session = AgentActivationSupervisor.child_ref(ctx.context.activation_id, :session)
    :ok = :sys.suspend(session)

    try do
      command = submit(ctx.room, ctx.caller, "A", "first")
      :ok = :sys.suspend(ctx.authority)

      try do
        caller = self()
        second = %{command | id: "another", correlation_id: "second", content: "B"}

        pending =
          Task.async(fn ->
            TestTransferConnection.run(second, fn ->
              ref = :gen_server.send_request(ctx.authority, {:send_text, second})
              send(caller, :second_queued)
              :gen_server.wait_response(ref, 2_000)
            end)
          end)

        assert_receive :second_queued, 1000
        :ok = :sys.resume(session)
        assert_receive {:test_agent_runtime_stream, _, _}, 1000
        :ok = :sys.resume(ctx.authority)
        assert {:reply, :ok} = Task.await(pending)
        assert_receive {:test_agent_runtime_stream, _, _}, 1000
        assert {:dispatch, attempt} = DataWait.request(ctx.context)
        assert attempt.caller_messages == ["A", "B"]
      after
        :sys.resume(ctx.authority)
      end
    after
      :sys.resume(session)
    end
  end

  test "another attachment cannot overwrite the current caller history", ctx do
    alias Vxpipe.CallEngine.Command.AttachConnection

    identity = [
      tenant_id: ctx.room.tenant_id,
      actor_id: "actor-demo",
      room_id: ctx.room.room_id,
      incarnation_id: ctx.room.incarnation_id,
      participant_id: ctx.caller.participant_id,
      deadline: DateTime.add(DateTime.utc_now(), 10, :second)
    ]

    {:ok, attach} = AttachConnection.new([connection_id: "second"] ++ identity)
    assert {:ok, _} = TestTransferConnection.attach(attach, nil)

    for {id, text} <- [{"second", "B1"}, {"idle-human", "A1"}, {"second", "B2"}] do
      {:ok, command} =
        SendText.new([connection_id: id, correlation_id: text, content: text] ++ identity)

      assert :ok = TestTransferConnection.send_text(command)
      assert_receive {:test_agent_runtime_stream, provider, _}
      reply(provider, :listener, nil)
      assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^text}}
    end

    binding = :sys.get_state(ctx.authority).connections["second"]
    context = %{ctx.context | attachment: binding.attachment, connection_id: "second"}
    assert {:dispatch, attempt} = DataWait.request(context)
    assert attempt.caller_messages == ["B1", "B2"]
  end

  test "a late reservation cannot reinstall a detached caller deadline", ctx do
    :sys.suspend(ctx.writer)
    context = Map.put(ctx.context, :admit_by, System.monotonic_time(:millisecond) + 2_000)
    ref = :gen_server.send_request(ctx.authority, {:request_data, context})
    assert map_size(:sys.get_state(ctx.authority).data_admissions) == 1
    # The writer handles reservation, then revocation. Keep both replies
    # behind the room's synchronous detach operation.
    callback = fn token, event, _ ->
      case event do
        {:in, {:"$gen_call", _, {:detach_connection, _, _}}} -> :sys.resume(ctx.writer)
        _ -> :ok
      end

      token
    end

    :ok = :sys.install(ctx.authority, {callback, make_ref()})

    try do
      detach(ctx)
    after
      :sys.remove(ctx.authority, callback)
      :sys.resume(ctx.writer)
    end

    assert {:reply, {:error, _}} = :gen_server.receive_response(ref, 500)
    state = :sys.get_state(ctx.authority)
    assert state.data_deadlines == %{}
    assert state.data_wait == nil
  end

  defp detach(ctx) do
    alias Vxpipe.CallEngine.{Command.AttachConnection, RoomAuthority}

    {:ok, command} =
      AttachConnection.new(
        tenant_id: ctx.room.tenant_id,
        actor_id: "actor-demo",
        room_id: ctx.room.room_id,
        incarnation_id: ctx.room.incarnation_id,
        participant_id: ctx.caller.participant_id,
        connection_id: "idle-human",
        deadline: DateTime.add(DateTime.utc_now(), 5, :second)
      )

    assert :ok =
             TestTransferConnection.run(command, fn ->
               RoomAuthority.detach_connection(ctx.authority, command, self())
             end)
  end

  test "detachment cannot leave a lookup blocking a replacement caller", ctx do
    assert {:dispatch, attempt} = DataWait.request(ctx.context)

    detach(ctx)

    state = :sys.get_state(ctx.authority)
    assert state.data_wait == nil
    refute Map.has_key?(state.data_deadlines, attempt.id)
    assert {:error, :expired} = TestDataRequestVoice.respond(Map.put(ctx, :id, attempt.id))
  end

  test "an open recognizer turn keeps its endpoint without spending an attempt", ctx do
    assert_receive {:test_stt_transport_started, stt, _}
    turn(stt, "StartOfTurn", 1, "still")
    assert_receive {:vxpipe_event, %ParticipantTurnStarted{}}
    assert {:error, :forbidden} = DataWait.request(ctx.context)
    assert :sys.get_state(ctx.writer).requests.attempts == %{}
    turn(stt, "EndOfTurn", 2, "still there")
    assert_receive {:test_agent_runtime_stream, _, _}
  end

  test "a waiting Opus recognizer receives silence and cannot replay a late caller frame", ctx do
    alias Vxpipe.CallEngine.Media.{Ingress, AudioFrame}
    assert_receive {:test_stt_transport_started, stt, _}

    ingress =
      :sys.get_state(ctx.authority).connections[ctx.context.connection_id].speech_to_text.ingress

    %{identity: identity, prepared_track: track} = :sys.get_state(ingress)
    assert {:dispatch, attempt} = DataWait.request(ctx.context)

    frame =
      struct!(
        AudioFrame,
        Map.merge(identity, track)
        |> Map.merge(%{
          sequence_number: 1,
          timestamp: 960,
          payload: <<1>>,
          received_at: System.monotonic_time(:millisecond)
        })
      )

    assert :ok = Ingress.push(ingress, frame)
    assert_receive {:test_stt_audio, ^stt, <<0xF8, 0xFF, 0xFE>>}, 1_000
    assert {:ok, _} = TestDataRequestVoice.respond(Map.put(ctx, :id, attempt.id))
    assert_receive {:test_agent_runtime_stream, _, _}

    assert :ok =
             Ingress.push(ingress, %{frame | sequence_number: 2, timestamp: 1920, payload: <<2>>})

    assert :ok =
             Ingress.push(ingress, %{
               frame
               | sequence_number: 3,
                 timestamp: 2880,
                 payload: <<3>>,
                 received_at: System.monotonic_time(:millisecond) + 1
             })

    assert_receive {:test_stt_audio, ^stt, <<3>>}, 1_000
    refute_received {:test_stt_audio, ^stt, <<1>>}
    refute_received {:test_stt_audio, ^stt, <<2>>}
  end

  test "typed input cannot interrupt the wait or initiate a turn", ctx do
    assert {:dispatch, _} = DataWait.request(ctx.context)

    {:ok, command} =
      SendText.new(
        tenant_id: ctx.room.tenant_id,
        actor_id: "actor-demo",
        room_id: ctx.room.room_id,
        incarnation_id: ctx.room.incarnation_id,
        participant_id: ctx.caller.participant_id,
        connection_id: "idle-human",
        correlation_id: "during",
        content: "Still there?",
        deadline: DateTime.add(DateTime.utc_now(), 5, :second)
      )

    assert {:error, %{code: :conversation_held}} = TestTransferConnection.send_text(command)
    refute_received {:test_agent_runtime_stream, _, _}
    refute_received {:vxpipe_event, %ParticipantTurnStarted{}}
  end

  test "caller speech never barges in on the announcement or reaches the private continuation",
       ctx do
    assert_receive {:test_stt_transport_started, stt, _}
    submit(ctx.room, ctx.caller, "Help", "lookup")
    assert_receive {:test_agent_runtime_stream, provider, _}
    assert {:dispatch, attempt} = DataWait.request(ctx.context)
    reply(provider, :speaker, "Let me check.")
    assert_receive {:test_tts_control, _, speak}
    assert JSON.decode!(speak)["text"] == "Let me check."
    begin_playback(ctx.voice, ctx.sink, "lookup", "lookup")
    wait = :sys.get_state(ctx.authority).data_wait
    send_utterance(ctx.authority, stt)
    refute_received {:vxpipe_event, %AgentTurnInterrupted{}}
    refute_received {:vxpipe_event, %ParticipantTurnStarted{modality: :audio}}
    refute_received {:vxpipe_event, %ParticipantTranscription{}}
    refute_received {:test_audio_output_interrupt, _, _, _}
    assert :sys.get_state(ctx.authority).data_wait == wait
    release_playback(ctx.sink)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{}}
    assert {:ok, _} = TestDataRequestVoice.respond(Map.put(ctx, :id, attempt.id))
    assert_receive {:test_agent_runtime_stream, continuation, request}

    refute Enum.any?(request.messages, fn msg ->
             is_binary(msg.content) and msg.content =~ "still there"
           end)

    reply(continuation, :listener, nil)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{}}
    submit(ctx.room, ctx.caller, "Thanks", "after")
    assert_receive {:test_agent_runtime_stream, _, _}
  end

  defp send_utterance(authority, stt) do
    parent = self()
    ref = make_ref()

    callback = fn token, event, _ ->
      case event do
        {:in, message} when elem(message, 0) == :vxpipe_stt_signal ->
          if elem(message, 3).kind == :turn_ended, do: send(parent, {:processed, token})

        _ ->
          :ok
      end

      token
    end

    :ok = :sys.install(authority, {callback, ref})
    turn(stt, "StartOfTurn", 1, "still")
    turn(stt, "EndOfTurn", 2, "still there")
    assert_receive {:processed, ^ref}, 1_000
    _ = :sys.get_state(authority)
    :ok = :sys.remove(authority, callback)
  end
end
