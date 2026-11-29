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

            chunk =
              if finish,
                do:
                  Map.put(chunk, :usage, %{
                    prompt_tokens: 10,
                    completion_tokens: 3,
                    total_tokens: 13
                  }),
                else: chunk

            "data: " <> JSON.encode!(chunk) <> "\n\n"
          end)

        {"text/event-stream", events <> "data: [DONE]\n\n"}
      end)

    config = config(url)
    tool = %ModelTool{name: "lookup", description: "Lookup", input_schema: %{"type" => "object"}}
    request = ModelRequest.new([Message.user("Lookup")], [tool], [], %{})
    assert {:ok, response} = Provider.stream(config, request, fn _ -> :ok end)
    assert response.usage.input_tokens == 10 and response.usage.output_tokens == 3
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

  for status <- [401, 429] do
    @tag capture_log: true
    test "a scoped #{status} response fails the request without exposing vendor details" do
      owner = self()

      plug = fn conn, _ ->
        send(
          owner,
          {:authenticated, conn.request_path,
           Plug.Conn.get_req_header(conn, "authorization") == ["Bearer test-only"]}
        )

        Plug.Conn.send_resp(conn, unquote(status), ~s({"error":"sensitive vendor detail"}))
      end

      server =
        start_supervised!({Bandit, plug: plug, ip: {127, 0, 0, 1}, port: 0, startup_log: false})

      {:ok, {_address, port}} = ThousandIsland.listener_info(server)
      config = config("http://127.0.0.1:#{port}")
      request = ModelRequest.new([Message.user("Hello")], [], [], %{})
      assert {:error, :provider_unavailable} = Provider.stream(config, request, fn _ -> :ok end)
      assert_receive {:authenticated, "/chat/completions", true}
    end
  end

  test "consumer abort on the first content delta retires the stream" do
    url =
      DialogueWireServer.start(self(), fn body ->
        events =
          Enum.map_join(["First", " second"], fn text ->
            frame = %{
              id: "stream",
              model: body["model"],
              choices: [%{delta: %{content: text}, index: 0, finish_reason: nil}]
            }

            "data: " <> JSON.encode!(frame) <> "\n\n"
          end)

        {"text/event-stream", events <> "data: [DONE]\n\n"}
      end)

    request = ModelRequest.new([Message.user("Hello")], [], [], %{})
    owner = self()

    assert {:error, _} =
             Provider.stream(config(url), request, fn text ->
               send(owner, {:delta, text})
               {:error, :cancelled}
             end)

    assert_received {:delta, "First"}
    refute_received {:delta, " second"}
  end

  defp config(url) do
    {:ok, options} = ProviderSelection.translate("mistral", "mistral-small-latest", %{}, %{})

    {:ok, config} =
      options
      |> Keyword.put(:api_key, "test-only")
      |> Keyword.update!(:generation_options, &Keyword.put(&1, :base_url, url))
      |> Provider.new()

    config
  end
end
