defmodule Vxpipe.AgentRuntime.Provider.SarvamStreamTest do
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
        refute inspect(body) =~ "PRIVATE_FIXTURE"

        if List.last(body["messages"])["role"] == "tool" do
          assert [
                   %{"role" => "assistant", "tool_calls" => [%{"id" => "call_1"}]},
                   %{"role" => "tool"}
                 ] = Enum.take(body["messages"], -2)

          assert %{"role" => "tool", "tool_call_id" => "call_1"} = List.last(body["messages"])
          sse([chunk(%{content: "Ready"}, "stop"), usage()])
        else
          sse([
            chunk(%{reasoning_content: "PRIVATE_FIXTURE"}, nil),
            chunk(
              %{
                tool_calls: [
                  %{
                    index: 0,
                    id: "call_",
                    type: "function",
                    function: %{name: "lookup", arguments: "{\"x\":"}
                  }
                ]
              },
              nil
            ),
            chunk(
              %{tool_calls: [%{index: 0, id: "1", function: %{arguments: "1}"}}]},
              "tool_calls"
            ),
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
             Provider.stream(config, request, fn text ->
               refute text =~ "PRIVATE_FIXTURE"
               :ok
             end)

    refute inspect(result) =~ "PRIVATE_FIXTURE"
    assert call.id == "call_1"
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
             Provider.stream(
               config,
               %{
                 continuation
                 | messages:
                     messages ++
                       [
                         Message.assistant(result.text, [call]),
                         Message.tool(call, %{"error" => "lookup unavailable"})
                       ]
               },
               fn _ -> :ok end
             )

    assert {:ok, %{text: "Ready", tool_calls: []}} =
             Provider.stream(config, continuation, fn _ -> :ok end)
  end

  test "truncated and failed streams cannot complete an utterance" do
    for frames <- [
          [],
          [chunk(%{reasoning_content: "PRIVATE_FIXTURE"}, "length")],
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

  test "a terminated hidden-only length limit cannot produce a spoken or public reply" do
    config =
      config(fn _ ->
        sse([chunk(%{reasoning_content: "SECRET_REASONING"}, "length"), usage()])
      end)

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        result =
          Provider.stream(
            config,
            ModelRequest.new([Message.user("Hello", :caller)], [], [], %{}),
            fn _text -> flunk("hidden-only stream produced public text") end
          )

        assert {:error, _} = result
        refute inspect(result) =~ "SECRET_REASONING"
      end)

    refute log =~ "SECRET_REASONING"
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

  test "rejected and rate-limited chat requests expose no provider detail" do
    for status <- [401, 429] do
      config =
        config(fn _ ->
          {status, "application/json", ~s({"error":{"message":"PRIVATE_DETAIL"}})}
        end)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          result =
            Provider.stream(
              config,
              ModelRequest.new([Message.user("Hello", :caller)], [], [], %{}),
              fn _ -> flunk("unexpected text") end
            )

          assert {:error, _} = result
          refute inspect(result) =~ "PRIVATE_DETAIL"
        end)

      refute log =~ "PRIVATE_DETAIL"
    end
  end

  defp config(response) do
    url = DialogueWireServer.start(self(), response)
    {:ok, opts} = ProviderSelection.translate("sarvam", "sarvam-105b", %{}, %{})
    opts = Keyword.update!(opts, :generation_options, &Keyword.put(&1, :base_url, url <> "/v2"))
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
      model: "sarvam-105b",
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
