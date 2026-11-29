defmodule Vxpipe.AgentRuntime.Provider.InworldStreamTest do
  use ExUnit.Case, async: true

  alias Vxpipe.AgentRuntime.{
    DialogueWireServer,
    Message,
    ModelRequest,
    ModelTool,
    ProviderSelection
  }

  alias Vxpipe.AgentRuntime.Provider.ReqLLM, as: Provider

  test "empty deltas, fragmented arguments and a tool result travel through the selected stream" do
    config =
      config(fn body ->
        if List.last(body["messages"])["role"] == "tool" do
          assert %{"role" => "tool", "tool_call_id" => "call_1"} = List.last(body["messages"])
          sse([chunk(%{content: "Ready"}, "stop"), usage()])
        else
          sse([
            chunk(%{}, nil),
            chunk(
              %{
                tool_calls: [
                  %{
                    index: 0,
                    id: "call_1",
                    type: "function",
                    function: %{name: "lookup", arguments: "{\"x\":"}
                  }
                ]
              },
              nil
            ),
            chunk(%{tool_calls: [%{index: 0, function: %{arguments: "1}"}}]}, "tool_calls"),
            usage()
          ])
        end
      end)

    messages = [Message.user("Check", :caller)]

    tool = %ModelTool{
      name: "lookup",
      description: "Look up x",
      input_schema: %{"type" => "object", "properties" => %{"x" => %{"type" => "number"}}}
    }

    request = ModelRequest.new(messages, [tool], [], %{})

    assert {:ok, %{tool_calls: [call]} = result} =
             Provider.stream(config, request, fn _ -> :ok end)

    assert call.arguments == %{"x" => 1}
    assert map_size(result.usage) > 0

    continuation =
      ModelRequest.new(
        messages ++
          [Message.assistant(result.text, [call]), Message.tool(call, %{"status" => "ready"})],
        [],
        [],
        %{}
      )

    assert {:ok, %{text: "Ready", tool_calls: []}} =
             Provider.stream(config, continuation, fn _ -> :ok end)
  end

  test "truncated and failed streams cannot complete an utterance" do
    for frames <- [
          [chunk(%{content: "Partial"}, nil)],
          [chunk(%{content: "Partial"}, "stop")],
          [chunk(%{content: "Partial"}, "stop"), usage()],
          [chunk(%{content: "Partial"}, nil), %{error: %{message: "fixture"}}]
        ] do
      config = config(fn _ -> sse(frames, "") end)

      assert {:error, _} =
               Provider.stream(
                 config,
                 ModelRequest.new([Message.user("Hello", :caller)], [], [], %{}),
                 fn _ -> :ok end
               )
    end
  end

  test "consumer cancellation stops delivery" do
    config =
      config(fn _ ->
        sse([chunk(%{content: "First"}, nil), chunk(%{content: "Second"}, "stop")])
      end)

    assert {:error, _} =
             Provider.stream(
               config,
               ModelRequest.new([Message.user("Hello", :caller)], [], [], %{}),
               fn _ -> {:error, :cancelled} end
             )
  end

  defp config(response) do
    url = DialogueWireServer.start(self(), response)
    {:ok, opts} = ProviderSelection.translate("inworld", "openai/gpt-5", %{}, %{})
    opts = Keyword.update!(opts, :generation_options, &Keyword.put(&1, :base_url, url <> "/v1"))
    {:ok, config} = Provider.new([api_key: "fixture"] ++ opts)
    config
  end

  defp sse(frames, tail \\ "data: [DONE]\n\n"),
    do:
      {"text/event-stream",
       Enum.map_join(frames, &("data: " <> JSON.encode!(&1) <> "\n\n")) <> tail}

  defp chunk(delta, reason),
    do: %{
      id: "fixture",
      model: "openai/gpt-5",
      object: "chat.completion.chunk",
      choices: [%{index: 0, delta: delta, finish_reason: reason}]
    }

  defp usage,
    do: %{
      id: "fixture",
      choices: [],
      usage: %{prompt_tokens: 10, completion_tokens: 2, total_tokens: 12}
    }
end
