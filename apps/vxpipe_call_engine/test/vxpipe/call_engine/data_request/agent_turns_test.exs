defmodule Vxpipe.CallEngine.DataRequest.AgentTurnsTest do
  use ExUnit.Case, async: false
  import Vxpipe.CallEngine.TestVoiceToolRoom
  alias Vxpipe.AgentRuntime.{ModelResponse, ToolCall}
  alias Vxpipe.CallEngine.Event.{AgentTurnCompleted, AgentTurnFailed, ToolCallCompleted}
  alias Vxpipe.CallEngine.TestDataRequestVoice, as: Voice

  setup tags do
    configure()
    Vxpipe.CallEngine.TestDataRequestHTTP.configure()

    Voice.start(
      settings: %{timeout_seconds: tags[:seconds] || 120},
      billing_transfer: tags[:transfer] || false,
      tools: %{"end_call" => %{type: "platform", tool: "hangup"}},
      wait_sounds: %{call_setup: nil}
    )
  end

  test "a spoken offer of help cannot start a lookup in that same response", ctx do
    submit(ctx.room, ctx.caller, "Is this the library?", "question")
    assert_receive {:test_agent_runtime_stream, model, _}
    offer = "How can I help with your library card or other services?"
    propose(model, ["unasked"], speaker_preamble(offer))

    assert_receive {:test_agent_runtime_stream, repair, request}, 1_000
    assert request.tools == []
    refute_received {:registered, _, _}
    refute_received {:test_tts_control, _, _}
    reply(repair, :speaker, "Yes, how can I help?")
    assert_receive {:test_tts_control, _, speak}
    assert JSON.decode!(speak)["text"] == "Yes, how can I help?"
    settle(ctx.voice, ctx.sink, "answer", "question")
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: "question"}}
    refute_received {:vxpipe_event, %ToolCallCompleted{tool_call_id: "unasked"}}

    submit(ctx.room, ctx.caller, "Check my card, please.", "explicit")
    assert_receive {:test_agent_runtime_stream, explicit, next}
    assert Enum.any?(next.tools, &(&1.name == "data_request"))
    propose(explicit, ["explicit"])
    {_id, body} = accept_delivery()
    assert body["caller"]["messages"] == ["Is this the library?", "Check my card, please."]
    assert_receive {:test_agent_runtime_stream, speaker, request}
    finish_silently(speaker, request)
    refute_received {:registered, _, _}
  end

  for {name, args} <- [
        {"end_call", %{"announcement" => "Goodbye."}},
        {"transfer", %{"destination" => "billing", "announcement" => "Transferring."}}
      ] do
    @tag transfer: true
    test "a lookup and an announced #{name} cannot start together", ctx do
      submit(ctx.room, ctx.caller, "Is this the library?", "question")
      assert_receive {:test_agent_runtime_stream, model, input}
      assert Enum.any?(input.tools, &(&1.name == unquote(name)))
      {:ok, lookup} = ToolCall.new(id: "lookup", name: "data_request", arguments: %{})

      {:ok, action} =
        ToolCall.new(id: "action", name: unquote(name), arguments: unquote(Macro.escape(args)))

      {:ok, response} = ModelResponse.new(text: "", tool_calls: [lookup, action])
      send(model, {:test_agent_runtime_response, {:ok, response}})

      assert_receive {:test_agent_runtime_stream, repair, request}, 1_000
      assert request.tools == []
      assert List.last(request.messages).content =~ "No lookup started"
      finish_silently(repair, request)
      refute_received {:registered, _, _}
      refute_received {:test_tts_control, _, _}
      refute_received {:vxpipe_event, %ToolCallCompleted{}}
    end
  end

  @tag seconds: 1
  test "an unadvertised poll cannot spend the retry or strand the wait", ctx do
    assert_poll_refused(ctx, "")
  end

  @tag seconds: 1
  test "speech with an unadvertised poll never claims the accepted lookup failed to start", ctx do
    assert_poll_refused(ctx, speaker_preamble("Let me check."))
  end

  defp assert_poll_refused(ctx, text) do
    submit(ctx.room, ctx.caller, "Please check.", "check")
    assert_receive {:test_agent_runtime_stream, model, _}
    propose(model, ["first"])
    {id, _} = accept_delivery()
    assert_receive {:test_agent_runtime_stream, speaker, cue}
    assert cue.tools == []
    propose(speaker, ["poll"], text)
    turn = cue.correlation.tool_context.correlation_id
    assert_receive {:vxpipe_event, %AgentTurnFailed{correlation_id: ^turn}}, 1_000
    assert_receive {:test_agent_runtime_stream, model, status}, 2_500

    assert %{
             "event" => "data_request_status",
             "data" => %{"request_id" => ^id, "outcome" => "timeout", "retry_eligible" => true}
           } = JSON.decode!(List.last(status.messages).content)

    refute_received {:vxpipe_event, %ToolCallCompleted{tool_call_id: "poll"}}
    refute_received {:registered, _, _}
    refute_received {:test_tts_control, _, _}
    finish_silently(model, status)
  end

  test "a new caller turn after rejection can be answered without starting an early retry", ctx do
    submit(ctx.room, ctx.caller, "Check my card.", "check")
    assert_receive {:test_agent_runtime_stream, model, _}
    propose(model, ["first"])
    {id, _} = accept_delivery()
    assert_receive {:test_agent_runtime_stream, speaker, cue}
    finish_silently(speaker, cue)

    denied = put_in(ctx.values["crm"]["found"], false)
    assert {:ok, _} = Voice.respond(Map.put(denied, :id, id))
    assert_receive {:test_agent_runtime_stream, responder, result}, 1_500
    assert JSON.decode!(List.last(result.messages).content)["data"]["success"] == false
    finish_silently(responder, result)

    submit(ctx.room, ctx.caller, "Could you try again?", "another")
    assert_receive {:test_agent_runtime_stream, next, _}
    propose(next, ["too-early", "poll"])

    for _ <- 1..2 do
      assert_receive {:vxpipe_event, %ToolCallCompleted{result: %{"status" => "pending"}}}, 1_000
    end

    assert_receive {:test_agent_runtime_stream, fallback, request}, 1_000
    assert request.tools == []
    reply(fallback, :speaker, "Would you like the desk to help?")
    assert_receive {:test_tts_control, _, spoken}
    assert JSON.decode!(spoken)["text"] == "Would you like the desk to help?"
    settle(ctx.voice, ctx.sink, "offer", request.correlation.tool_context.correlation_id)
    refute_received {:registered, _, _}
    refute_receive {:test_agent_runtime_stream, _, _}, 200
  end

  test "duplicate proposals retain the pending receipt without prompting a second reply", ctx do
    submit(ctx.room, ctx.caller, "Please check.", "check")
    assert_receive {:test_agent_runtime_stream, model, _}
    propose(model, ["first", "other"])
    {id, _} = accept_delivery()
    assert_receive {:vxpipe_event, %ToolCallCompleted{result: %{"status" => "pending"}}}, 1_000
    assert_receive {:test_agent_runtime_stream, speaker, request}, 1_000
    assert List.last(request.messages).content =~ "requested"
    reply(speaker, :speaker, "Let me check.")
    assert_receive {:test_tts_control, _, _}
    settle(ctx.voice, ctx.sink, "check", request.correlation.tool_context.correlation_id)
    assert_receive {:test_audio_output, _, %{audio_scope: :private, correlation_id: audio}}, 1_000
    assert {:ok, _} = Voice.respond(Map.put(ctx, :id, id))
    assert_receive {:test_audio_output_interrupt, _, ^audio, _}, 1_000
    assert_receive {:test_agent_runtime_stream, model, result}, 1_500
    assert List.last(result.messages).content =~ "call_variables_updated"
    assert Enum.count(result.messages, &(&1.content =~ ~s("status":"pending"))) == 1
    finish_silently(model, result)
    refute_received {:registered, _, _}
    refute_received {:test_tts_control, _, _}
  end

  defp propose(model, ids, text \\ "") do
    calls =
      for id <- ids do
        {:ok, call} = ToolCall.new(id: id, name: "data_request", arguments: %{})
        call
      end

    {:ok, response} = ModelResponse.new(text: text, tool_calls: calls)
    send(model, {:test_agent_runtime_response, {:ok, response}})
  end

  defp accept_delivery do
    assert_receive {:registered, worker, attempt}, 1_000
    refute attempt.retry?
    send(worker, :registered)
    assert_receive {:sent, ^worker, body}, 1_000
    assert body["request_id"] == attempt.id
    send(worker, {:ack, 202})
    {attempt.id, body}
  end

  defp finish_silently(model, request) do
    reply(model, :listener, nil)
    turn = request.correlation.tool_context.correlation_id
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^turn}}, 1_000
  end
end
