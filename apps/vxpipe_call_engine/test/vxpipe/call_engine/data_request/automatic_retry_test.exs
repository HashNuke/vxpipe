defmodule Vxpipe.CallEngine.DataRequest.AutomaticRetryTest do
  use ExUnit.Case, async: false
  import Vxpipe.CallEngine.TestVoiceToolRoom

  alias Vxpipe.AgentRuntime.{ModelResponse, ToolCall}
  alias Vxpipe.CallEngine.Event.{AgentTurnCompleted, ToolCallCompleted}
  alias Vxpipe.CallEngine.RoomAuthority.DataWait
  alias Vxpipe.CallEngine.TestDataRequestVoice, as: Voice

  setup tags do
    configure()
    Vxpipe.CallEngine.TestDataRequestHTTP.configure()

    Voice.start(
      settings: %{
        timeout_seconds: 1,
        retry_limit: tags[:limit] || 1,
        retry_mode: "automatic",
        evidence_sections: ["crm"]
      },
      billing_transfer: if(tags[:transfer], do: :keypad, else: false),
      wait_sounds: %{call_setup: nil}
    )
  end

  test "only playout and an uninterrupted second allow the engine to send a new request", ctx do
    first = start_lookup(ctx)
    {speaker, request} = timeout(first, 1)
    turn = notice(ctx, speaker, request)
    refute_receive {:registered, _, _}, 1_100
    assert {:error, :expired} = Voice.respond(first)
    release_playback(ctx.sink)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^turn}}
    refute_receive {:registered, _, _}, 800
    second = retry(ctx, first)
    assert {:error, :expired} = Voice.respond(first)
    assert {:ok, receipt} = Voice.respond(second)
    assert_receive {:test_agent_runtime_stream, agent, result}, 1_500
    assert %{"request_id" => id, "success" => true} = data(result)
    assert id == second.id
    assert Enum.any?(result.tools, &(&1.name == "data_request"))
    finish(agent, result)
    assert {:ok, replay} = Voice.respond(second)
    assert replay.event_id == receipt.event_id
    refute_received {:registered, _, _}
    refute_received {:test_agent_runtime_stream, _, _}
  end

  @tag limit: 2
  test "two retries allow three windows and one last turn for the fallback", ctx do
    first = start_lookup(ctx)
    second = continue(ctx, first, 2)
    third = continue(ctx, second, 1)
    assert length(Enum.uniq([first.id, second.id, third.id])) == 3
    {speaker, request} = timeout(third, 0)
    assert Enum.any?(request.tools, &(&1.name == "data_request"))
    assert {:ok, :exhausted} = DataWait.request(%{ctx.context | tool_call_id: "one-too-many"})
    finish(speaker, request)
    refute_received {:registered, _, _}
  end

  @tag limit: 0
  test "zero retries releases the first timeout to the fallback", ctx do
    first = start_lookup(ctx)
    {speaker, request} = timeout(first, 0)
    finish(speaker, request)
    refute_received {:registered, _, _}
  end

  test "caller input in the grace period cancels the retry, including a late timer", ctx do
    first = start_lookup(ctx)
    {speaker, request} = timeout(first, 1)
    turn = notice(ctx, speaker, request)
    release_playback(ctx.sink)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^turn}}
    submit(ctx.room, ctx.caller, "Stop. I changed my mind.", "stop")
    assert_receive {:test_agent_runtime_stream, agent, next}
    assert JSON.decode!(List.last(next.messages).content)["message"] == "Stop. I changed my mind."
    finish(agent, next)
    refute_receive {:registered, _, _}, 1_200
    assert {:error, :expired} = Voice.respond(first)
    refute_received {:test_agent_runtime_stream, _, _}
  end

  test "a silent agent cannot authorize an unheard retry and gets the fallback", ctx do
    first = start_lookup(ctx)
    {speaker, request} = timeout(first, 1)
    finish(speaker, request)
    assert_receive {:test_agent_runtime_stream, agent, answer}, 1_500
    assert %{"outcome" => "timeout", "retry_eligible" => false} = data(answer)
    refute Map.has_key?(data(answer), "retry_scheduled")
    assert Enum.any?(answer.tools, &(&1.name == "data_request"))
    finish(agent, answer)
    refute_receive {:registered, _, _}, 1_100
    refute_received {:test_agent_runtime_stream, _, _}
  end

  test "a negative decision never schedules another attempt", ctx do
    first = start_lookup(ctx)
    denied = put_in(first.values["crm"]["found"], false)
    assert {:ok, _} = Voice.respond(denied)
    assert_receive {:test_agent_runtime_stream, agent, request}, 1_500
    assert %{"success" => false} = data(request)
    finish(agent, request)
    refute_receive {:registered, _, _}, 1_100
    refute_received {:test_agent_runtime_stream, _, _}
  end

  @tag :transfer
  test "a keypad transfer retires the retry as soon as the handoff starts", ctx do
    first = start_lookup(ctx)
    {speaker, request} = timeout(first, 1)
    turn = notice(ctx, speaker, request)
    release_playback(ctx.sink)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^turn}}

    assert {:ok, :started} =
             Vxpipe.CallEngine.TestTransferConnection.run(ctx.context, fn ->
               Vxpipe.CallEngine.keypad_input(
                 ctx.room.tenant_id,
                 ctx.room.room_id,
                 ctx.room.incarnation_id,
                 ctx.caller.participant_id,
                 "6",
                 %{source: :media_stream, event_id: "retry-transfer"}
               )
             end)

    assert :sys.get_state(ctx.authority).data_retry == nil
    refute_receive {:registered, _, _}, 1_100
  end

  test "an accepted caller question cancels a retry while the writer is reserving it", ctx do
    first = start_lookup(ctx)
    {speaker, request} = timeout(first, 1)
    turn = notice(ctx, speaker, request)
    release_playback(ctx.sink)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^turn}}
    %{phase: :quiet, timer: timer} = :sys.get_state(ctx.authority).data_retry
    Process.cancel_timer(timer)
    :sys.suspend(ctx.writer)

    try do
      send(ctx.authority, {:timeout, timer, :data_retry})
      assert %{phase: :admitting} = :sys.get_state(ctx.authority).data_retry
      submit(ctx.room, ctx.caller, "Please stop.", "cancel-during-admission")
      assert :sys.get_state(ctx.authority).data_retry == nil
    after
      :sys.resume(ctx.writer)
    end

    assert_receive {:test_agent_runtime_stream, agent, input}, 1_500
    finish(agent, input)
    refute_receive {:registered, _, _}, 400
    state = :sys.get_state(ctx.authority)
    assert state.data_wait == nil
    assert state.data_playback == nil
    assert state.data_deadlines == %{}
    life = :sys.get_state(ctx.writer).requests.owners[ctx.context.agent_participant_id].lifecycle
    refute life.pending
    assert life.wait == nil
    assert life.attempts == 1
  end

  test "stalled notice playout times out into one usable fallback turn", ctx do
    first = start_lookup(ctx)
    {speaker, request} = timeout(first, 1)
    turn = notice(ctx, speaker, request)
    %{phase: :announcing, timer: timer} = :sys.get_state(ctx.authority).data_retry
    send(ctx.authority, {:timeout, timer, :data_retry})
    assert_receive {:test_audio_output_interrupt, _, ^turn, _}, 1_000
    assert_receive {:test_agent_runtime_stream, agent, answer}, 1_500
    assert %{"outcome" => "timeout", "retry_eligible" => false} = data(answer)
    refute Map.has_key?(data(answer), "retry_scheduled")
    finish(agent, answer)
    send(ctx.authority, {:timeout, timer, :data_retry})
    refute_receive {:registered, _, _}, 1_100
    refute_received {:test_agent_runtime_stream, _, _}
    assert :sys.get_state(ctx.authority).data_dispatch == nil
  end

  test "a model poll cannot bypass the quiet period or spend the reserved attempt", ctx do
    first = start_lookup(ctx)
    {speaker, request} = timeout(first, 1)
    turn = notice(ctx, speaker, request)
    assert {:ok, :exhausted} = DataWait.request(%{ctx.context | tool_call_id: "manual-poll"})
    refute_received {:registered, _, _}
    release_playback(ctx.sink)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^turn}}
    second = retry(ctx, first)
    assert {:ok, _} = Voice.respond(second)
    assert_receive {:test_agent_runtime_stream, agent, result}, 1_500
    finish(agent, result)
  end

  test "a second sentence must finish playing before the pause begins", ctx do
    first = start_lookup(ctx)
    {speaker, request} = timeout(first, 1)
    turn = request.correlation.tool_context.correlation_id
    reply(speaker, :speaker, "I haven't heard back yet. I'll try again.")
    assert_receive {:test_tts_control, _, first_chunk}
    assert JSON.decode!(first_chunk)["text"] == "I haven't heard back yet."
    settle(ctx.voice, ctx.sink, "sentence-one", turn)
    assert_receive {:test_tts_control, _, last_chunk}
    assert JSON.decode!(last_chunk)["text"] == "I'll try again."
    begin_playback(ctx.voice, ctx.sink, "sentence-two", turn)
    refute_receive {:registered, _, _}, 1_100
    release_playback(ctx.sink)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^turn}}
    refute_receive {:registered, _, _}, 800
    second = retry(ctx, first)
    assert {:ok, _} = Voice.respond(second)
    assert_receive {:test_agent_runtime_stream, agent, result}, 1_500
    finish(agent, result)
  end

  test "discarding the second sentence cannot authorize a retry from partial speech", ctx do
    first = start_lookup(ctx)
    {speaker, request} = timeout(first, 1)
    turn = request.correlation.tool_context.correlation_id
    reply(speaker, :speaker, "I haven't heard back yet. I'll try again.")
    assert_receive {:test_tts_control, _, _}
    settle(ctx.voice, ctx.sink, "sentence-one", turn)
    assert_receive {:test_tts_control, _, _}
    begin_playback(ctx.voice, ctx.sink, "sentence-two", turn)
    state = :sys.get_state(ctx.authority)
    cap = state.text_to_speech_capability.pid

    [target] =
      Vxpipe.CallEngine.RoomAuthority.TurnState.speech_targets(state, state.data_retry.command)

    send(ctx.authority, {:vxpipe_tts_playback, cap, target, :discarded})
    assert_receive {:test_agent_runtime_stream, agent, answer}, 1_500
    assert %{"outcome" => "timeout", "retry_eligible" => false} = data(answer)
    finish(agent, answer)
    refute_received {:registered, _, _}
  end

  test "caller interruption during the retry notice retires it before any dispatch", ctx do
    first = start_lookup(ctx)
    {speaker, request} = timeout(first, 1)
    notice(ctx, speaker, request)
    submit(ctx.room, ctx.caller, "Actually, stop.", "barge")
    assert_receive {:test_agent_runtime_stream, agent, next}, 1_500
    assert JSON.decode!(List.last(next.messages).content)["message"] == "Actually, stop."
    finish(agent, next)
    refute_receive {:registered, _, _}, 1_100
    refute_received {:test_agent_runtime_stream, _, _}
  end

  test "a change to the authorized evidence during the pause prevents a fresh export", ctx do
    first = start_lookup(ctx)
    {speaker, request} = timeout(first, 1)
    turn = notice(ctx, speaker, request)
    release_playback(ctx.sink)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^turn}}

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

    refute_receive {:registered, _, _}, 1_300
    refute_received {:test_agent_runtime_stream, _, _}
    lifecycle = GenServer.whereis(:sys.get_state(ctx.authority).call_lifecycle)
    assert :sys.get_state(lifecycle).idle == :armed
  end

  defp start_lookup(ctx) do
    submit(ctx.room, ctx.caller, "Please check my card.", "check")
    assert_receive {:test_agent_runtime_stream, provider, _}
    {:ok, call} = ToolCall.new(id: "lookup", name: "data_request", arguments: %{})
    {:ok, response} = ModelResponse.new(text: "", tool_calls: [call])
    send(provider, {:test_agent_runtime_response, {:ok, response}})
    first = accept(ctx, false)
    assert_receive {:vxpipe_event, %ToolCallCompleted{tool_call_id: "lookup"}}
    assert_receive {:test_agent_runtime_stream, speaker, request}
    assert request.tools == []
    reply(speaker, :speaker, "I'm checking your card.")
    assert_receive {:test_tts_control, _, _}
    turn = request.correlation.tool_context.correlation_id
    settle(ctx.voice, ctx.sink, "check", turn)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^turn}}
    playing(first, nil)
  end

  defp accept(ctx, retry?) do
    assert_receive {:registered, worker, attempt}, 2_000
    assert attempt.retry? == retry?
    assert attempt.deadline > System.monotonic_time(:millisecond)
    send(worker, :registered)
    assert_receive {:sent, ^worker, body}, 1_000
    assert body["request_id"] == attempt.id
    assert body["caller"]["messages"] == ["Please check my card."]
    assert Map.keys(body["variables"]) == ["crm"]
    send(worker, {:ack, 202})
    Map.put(ctx, :id, attempt.id)
  end

  defp playing(ctx, previous) do
    assert_receive {:test_audio_output, _, %{audio_scope: :private, correlation_id: audio}}
                   when audio != previous,
                   1_000

    Map.put(ctx, :audio, audio)
  end

  defp timeout(attempt, remaining) do
    audio = attempt.audio
    assert_receive {:test_audio_output_interrupt, _, ^audio, _}, 2_000
    drain_finished_audio(audio)
    assert_receive {:test_agent_runtime_stream, speaker, request}, 1_500

    assert %{
             "outcome" => "timeout",
             "retry_eligible" => false,
             "request_id" => id,
             "retries_remaining" => ^remaining
           } = data(request)

    assert id == attempt.id

    if remaining > 0 do
      assert data(request)["retry_scheduled"] == true
      assert request.tools == []
    else
      refute Map.has_key?(data(request), "retry_scheduled")
    end

    {speaker, request}
  end

  defp drain_finished_audio(audio) do
    receive do
      {:test_audio_output, _, %{correlation_id: ^audio}} -> drain_finished_audio(audio)
    after
      0 -> :ok
    end
  end

  defp data(request), do: JSON.decode!(List.last(request.messages).content)["data"]

  defp continue(ctx, previous, remaining) do
    {speaker, request} = timeout(previous, remaining)
    turn = notice(ctx, speaker, request)
    release_playback(ctx.sink)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^turn}}
    retry(ctx, previous)
  end

  defp retry(ctx, previous) do
    next = accept(ctx, true)
    refute next.id == previous.id
    refute_received {:test_agent_runtime_stream, _, _}
    refute_received {:test_tts_control, _, _}
    playing(next, previous.audio)
  end

  defp notice(ctx, speaker, request) do
    text = "I haven't heard back yet, so I'll try again."
    reply(speaker, :speaker, text)
    assert_receive {:test_tts_control, _, command}
    assert JSON.decode!(command)["text"] == text
    turn = request.correlation.tool_context.correlation_id
    begin_playback(ctx.voice, ctx.sink, turn, turn)
    turn
  end

  defp finish(speaker, request) do
    reply(speaker, :listener, nil)
    turn = request.correlation.tool_context.correlation_id
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^turn}}, 1_000
  end
end
