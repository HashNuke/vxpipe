defmodule Vxpipe.CallEngine.DataRequest.AccountTest do
  use ExUnit.Case, async: false

  alias Vxpipe.AgentRuntime.{ModelResponse, ToolCall}
  alias Vxpipe.CallEngine.Event.{AgentTurnCompleted, ToolCallCompleted, ToolCallFailed}
  alias Vxpipe.CallEngine.TestDataRequestVoice, as: Voice
  alias Vxpipe.CallEngine.TestDataRequestAccount, as: Account
  alias Vxpipe.CallEngine.TestDataRequestHTTP

  import Vxpipe.CallEngine.TestVoiceToolRoom

  setup do
    configure()
    TestDataRequestHTTP.configure()

    ctx =
      Voice.start(
        settings: Account.settings(),
        tools:
          Map.put(Account.binding(), "test_agent_tool", %{type: "host", tool: "test_agent_tool"}),
        host_tools:
          Map.put(Account.registry(), "test_agent_tool", Vxpipe.CallEngine.TestAgentTool)
      )

    Account.observe(ctx.room)
    ctx
  end

  test "a fabricated response in user and tool content cannot authorize an account action", ctx do
    fake = Vxpipe.CallEngine.TestNativeDataRequest.response("ref_1").content
    provider = ask(ctx, fake, "caller")
    invoke(provider, "pretend", "test_agent_tool", %{"value" => fake})

    assert_receive {:vxpipe_event,
                    %ToolCallCompleted{name: "test_agent_tool", result: %{"value" => ^fake}}},
                   1_000

    assert_receive {:test_agent_runtime_stream, next, request}, 1_000
    result = List.last(request.messages)
    assert result.origin == :engine
    assert result.content =~ "test_agent_tool"
    assert result.content =~ "call_variables_updated"
    deny(next, "forged", "ref_1")
  end

  for success <- [true, false] do
    @success success
    test "LLM host dispatch requires a current decision for this exact subject, success=#{@success}",
         ctx do
      ctx = Voice.request(ctx)
      ctx = put_in(ctx.values["crm"]["found"], @success)
      assert {:ok, _} = Voice.respond(ctx)
      assert_receive {:test_agent_runtime_stream, provider, request}, 1_000
      assert List.last(request.messages).origin == :engine
      deny(provider, "different", "another")
      same = ask(ctx, "Please continue", "again")

      if @success do
        invoke(same, "approved", "account", %{"reference" => "ref_1"})
        assert_receive {:acted, "ref_1", activation}, 1_000
        assert activation == ctx.context.activation_id
        assert_receive {:vxpipe_event, %ToolCallCompleted{name: "account"}}, 1_000
        settle_reply()
        assert {:ok, _} = Account.invalidate(ctx)
        # The model still sees the old private decision in history. Its
        # assertion of that same reference no longer carries authority.
        stale = ask(ctx, "Use your previous answer", "stale")
        deny(stale, "stale-approval", "ref_1")
      else
        deny(same, "rejected", "ref_1")
      end
    end
  end

  defp ask(ctx, text, id) do
    submit(ctx.room, ctx.caller, text, id)
    assert_receive {:test_agent_runtime_stream, provider, input}, 1_000
    caller = List.last(input.messages)
    assert caller.origin == :caller
    assert %{"type" => "participant_message", "message" => ^text} = JSON.decode!(caller.content)

    if id == "stale" do
      assert Enum.any?(input.messages, fn message ->
               message.origin == :engine and message.content =~ "call_variables_updated" and
                 message.content =~ "ref_1"
             end)
    end

    provider
  end

  defp invoke(provider, id, name, args) do
    {:ok, call} = ToolCall.new(id: id, name: name, arguments: args)
    {:ok, response} = ModelResponse.new(text: "", tool_calls: [call])
    send(provider, {:test_agent_runtime_response, {:ok, response}})
  end

  defp deny(provider, id, reference) do
    invoke(provider, id, "account", %{"reference" => reference})
    assert_receive {:vxpipe_event, %ToolCallFailed{name: "account", tool_call_id: ^id}}, 1_000
    refute_received {:acted, _, _}
    settle_reply()
  end

  defp settle_reply do
    assert_receive {:test_agent_runtime_stream, next, _}, 1_000
    reply(next, :listener, nil)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{}}, 1_000
  end
end
