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

  test "held audio never reaches a recognizer that could publish a late turn", ctx do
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
