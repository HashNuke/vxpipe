defmodule Vxpipe.AgentRuntime.Provider.MistralChatTest do
  use ExUnit.Case, async: false

  alias Vxpipe.AgentRuntime.{
    DialogueWireServer,
    Message,
    ModelRequest,
    ModelTool,
    ProviderSelection
  }

  alias Vxpipe.AgentRuntime.Provider.ReqLLM, as: Provider

  test "replays the nine-character native ID and reconstructs fragmented arguments" do
    url =
      DialogueWireServer.start(self(), fn body ->
        frames =
          if List.last(body["messages"])["role"] == "tool" do
            [{%{content: "It "}, nil}, {%{content: "worked."}, "stop"}]
          else
            [
              {%{
                 tool_calls: [
                   %{
                     index: 0,
                     id: "AbC12345x",
                     type: "function",
                     function: %{name: "lookup", arguments: "{\"x\":"}
                   }
                 ]
               }, nil},
              {%{tool_calls: [%{index: 0, function: %{arguments: "7}"}}]}, "tool_calls"}
            ]
          end

        events =
          Enum.map_join(frames, fn {delta, finish} ->
            chunk = %{
              id: "fixture",
              model: body["model"],
              choices: [%{index: 0, delta: delta, finish_reason: finish}]
            }

            "data: " <> JSON.encode!(chunk) <> "\n\n"
          end)

        {"text/event-stream", events <> "data: [DONE]\n\n"}
      end)

    {:ok, options} = ProviderSelection.translate("mistral", "mistral-small-latest", %{}, %{})

    {:ok, config} =
      options
      |> Keyword.put(:api_key, "test-only")
      |> Keyword.update!(:generation_options, &Keyword.put(&1, :base_url, url))
      |> Provider.new()

    tool = %ModelTool{name: "lookup", description: "Lookup", input_schema: %{"type" => "object"}}
    request = ModelRequest.new([Message.user("Lookup")], [tool], [], %{})
    assert {:ok, response} = Provider.stream(config, request, fn _ -> :ok end)
    assert [%{id: "AbC12345x", arguments: %{"x" => 7}} = call] = response.tool_calls
    assert_receive {:encoded_request, %{"model" => "mistral-small-latest"}}
    assistant = Message.assistant(response.text, response.tool_calls, response.provider_replay)

    next = %{
      request
      | messages: request.messages ++ [assistant, Message.tool(call, %{"ok" => true})]
    }

    assert {:ok, %{text: "It worked."}} = Provider.stream(config, next, fn _ -> :ok end)
    assert_receive {:encoded_request, %{"messages" => messages}}

    assert [%{"tool_calls" => [%{"id" => "AbC12345x"}]}, %{"tool_call_id" => "AbC12345x"}] =
             Enum.take(messages, -2)
  end
end
