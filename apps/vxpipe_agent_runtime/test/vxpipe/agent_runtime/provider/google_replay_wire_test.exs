defmodule Vxpipe.AgentRuntime.Provider.GoogleReplayWireTest do
  use ExUnit.Case, async: false

  alias Vxpipe.AgentRuntime.{DialogueWireServer, Message, ModelRequest, ModelTool}
  alias Vxpipe.AgentRuntime.Provider.ReqLLM, as: Provider

  @tag capture_log: true
  test "a mixed server tool history cannot dispatch a call with an incomplete replay" do
    for streaming <- [false, true] do
      url =
        DialogueWireServer.start(self(), fn _ ->
          parts = [
            %{toolCall: %{id: "search_1", toolType: "GOOGLE_SEARCH", args: %{query: "weather"}}},
            %{toolResponse: %{id: "search_1", toolType: "GOOGLE_SEARCH", response: %{}}},
            %{functionCall: %{id: "lookup_1", name: "lookup", args: %{}}, thoughtSignature: "sig"}
          ]

          data =
            JSON.encode!(%{
              candidates: [%{content: %{role: "model", parts: parts}, finishReason: "STOP"}]
            })

          if streaming,
            do: {"text/event-stream", "data: " <> data <> "\n\n"},
            else: {"application/json", data}
        end)

      {:ok, config} =
        Provider.new(
          api_key: "test-only",
          model: "google:gemini-3.5-flash-lite",
          streaming: streaming,
          generation_options: [base_url: url, google_grounding: %{enable: true}]
        )

      tool = %ModelTool{
        name: "lookup",
        description: "Lookup",
        input_schema: %{"type" => "object", "properties" => %{}}
      }

      request = ModelRequest.new([Message.user("Lookup")], [tool], [], %{})
      assert {:error, :invalid_provider_response} = generate(config, request, streaming)
    end
  end

  @tag capture_log: true
  test "a saved v1 record restores signed text, an empty carrier and private thinking" do
    # The former decoder recorded explicit thought:false and signature-only parts.
    replay = %{
      "format" => "google_generate_content_v1",
      "provider" => "google",
      "model" => "gemini-3.5-flash-lite",
      "wire_model" => "gemini-3.5-flash-lite",
      "source_digest" => "87cac505b535b1146d189df91393cbff293f21f3df75d3f0185959ef0ad54038",
      "parts" => [
        %{
          "kind" => "public",
          "offset" => 0,
          "bytes" => 2,
          "attributes" => %{"thought" => false, "thoughtSignature" => "public"}
        },
        %{
          "kind" => "thinking",
          "text" => "private",
          "attributes" => %{"thought" => true, "thoughtSignature" => "thinking"}
        },
        %{"kind" => "empty", "attributes" => %{"thoughtSignature" => "tail"}}
      ]
    }

    url =
      DialogueWireServer.start(self(), fn _ ->
        {"application/json",
         JSON.encode!(%{
           candidates: [
             %{content: %{role: "model", parts: [%{text: "next"}]}, finishReason: "STOP"}
           ]
         })}
      end)

    {:ok, config} =
      Provider.new(
        api_key: "test-only",
        model: "google:gemini-3.5-flash-lite",
        streaming: false,
        generation_options: [base_url: url]
      )

    history = [Message.user("Hello"), Message.assistant("Hi", [], replay), Message.user("Again")]
    assert {:ok, _response} = Provider.generate(config, ModelRequest.new(history, [], [], %{}))
    assert_receive {:encoded_request, %{"contents" => [_, %{"parts" => parts}, _]}}

    assert parts == [
             %{"text" => "private", "thought" => true, "thoughtSignature" => "thinking"},
             %{"text" => "Hi", "thoughtSignature" => "public"},
             %{"text" => "", "thoughtSignature" => "tail"}
           ]
  end

  @tag capture_log: true
  test "public signatures stay on the matching text, including an empty final part" do
    text =
      ~s({"type":"participant_message","participant_id":"agent","agent_mode":"speaker","message":"Café"})

    layouts = [
      [%{"text" => text, "thoughtSignature" => "public-signature"}],
      [%{"text" => text}, %{"text" => "", "thoughtSignature" => "tail-signature"}],
      [
        %{"text" => "{", "thoughtSignature" => "first-signature"},
        %{"text" => binary_part(text, 1, byte_size(text) - 1)}
      ]
    ]

    for parts <- layouts,
        streaming <- [false, true],
        strategy <- [:google_object, :portable_json] do
      url =
        DialogueWireServer.start(self(), fn _ ->
          if streaming do
            events =
              Enum.map(parts, fn part ->
                %{candidates: [%{content: %{role: "model", parts: [part]}}]}
              end)

            events = events ++ [%{candidates: [%{finishReason: "STOP"}]}]

            {"text/event-stream",
             Enum.map_join(events, "", &("data: " <> JSON.encode!(&1) <> "\n\n"))}
          else
            {"application/json",
             JSON.encode!(%{
               candidates: [%{content: %{role: "model", parts: parts}, finishReason: "STOP"}]
             })}
          end
        end)

      {:ok, config} =
        Provider.new(
          api_key: "test-only",
          model: "google:gemini-3.5-flash-lite",
          streaming: streaming,
          generation_options: [base_url: url]
        )

      config = %{config | reply_strategy: strategy}

      request = %{
        ModelRequest.new([Message.user("Hello")], [], [], %{})
        | reply_protocol: :mode_message_v1
      }

      assert {:ok, response} = generate(config, request, streaming)
      assert response.text == text
      refute response.provider_replay == %{}
      assert_receive {:encoded_request, _}
      assistant = Message.assistant(response.text, [], response.provider_replay)

      assert {:ok, _} =
               generate(
                 config,
                 %{request | messages: request.messages ++ [assistant, Message.user("Again")]},
                 streaming
               )

      assert_receive {:encoded_request, body}
      assert [_, %{"role" => "model", "parts" => ^parts}, _] = body["contents"]
    end
  end

  @tag capture_log: true
  test "a mixed preamble replays verbatim with its signed call, running response and private outcome" do
    preamble =
      ~s({"type":"participant_message","participant_id":"agent","agent_mode":"speaker","message":"Let me check."})

    parts = [
      %{"text" => preamble},
      %{
        "functionCall" => %{"name" => "structured_output", "args" => JSON.decode!(preamble)},
        "thoughtSignature" => "call-signature"
      }
    ]

    for streaming <- [false, true], strategy <- [:google_object, :portable_json] do
      url =
        DialogueWireServer.start(self(), fn body ->
          output =
            if JSON.encode!(body) =~ "functionResponse",
              do: [
                %{
                  text:
                    ~s({"type":"participant_message","participant_id":"agent","agent_mode":"listener","message":null})
                }
              ],
              else: parts

          payload =
            JSON.encode!(%{
              candidates: [%{content: %{role: "model", parts: output}, finishReason: "STOP"}]
            })

          if streaming,
            do: {"text/event-stream", "data: " <> payload <> "\n\n"},
            else: {"application/json", payload}
        end)

      {:ok, config} =
        Provider.new(
          api_key: "test-only",
          model: "google:gemini-3.5-flash-lite",
          streaming: streaming,
          generation_options: [base_url: url]
        )

      config = %{config | reply_strategy: strategy}

      tool = %ModelTool{
        name: "structured_output",
        description: "Lookup",
        input_schema: %{"type" => "object", "properties" => %{}}
      }

      request = %{
        ModelRequest.new([Message.user("Lookup")], [tool], [], %{})
        | reply_protocol: :mode_message_v1
      }

      assert {:ok, response} = generate(config, request, streaming)
      assert response.text == preamble
      assert [call] = response.tool_calls
      assert call.name == "structured_output"
      assert call.arguments == JSON.decode!(preamble)
      assert response.provider_metadata.finish_reason == :tool_calls
      assert is_binary(call.id) and call.id != ""
      assert_receive {:encoded_request, _}
      assistant = Message.assistant(response.text, response.tool_calls, response.provider_replay)

      assert {:ok, _} =
               generate(
                 config,
                 %{
                   request
                   | messages:
                       request.messages ++
                         [
                           assistant,
                           Message.tool(call, %{"status" => "running"}),
                           Message.user("Tool completed with Florida", :engine)
                         ]
                 },
                 streaming
               )

      assert_receive {:encoded_request, body}

      assert [
               _,
               %{"role" => "model", "parts" => ^parts},
               %{
                 "role" => "user",
                 "parts" => [%{"functionResponse" => result}, %{"text" => outcome}]
               }
             ] = body["contents"]

      assert outcome =~ "Florida"
      refute Map.has_key?(result, "id")
    end
  end

  @tag capture_log: true
  test "reasoning on an ordinary native dialogue reply remains private and replayable" do
    text =
      ~s({"type":"participant_message","participant_id":"agent","agent_mode":"speaker","message":"Hello."})

    for {streaming, strategy} <- [
          {true, :google_object},
          {false, :portable_json},
          {true, :portable_json}
        ] do
      url =
        DialogueWireServer.start(self(), fn _ ->
          payload =
            JSON.encode!(%{
              candidates: [
                %{
                  content: %{
                    role: "model",
                    parts: [
                      %{
                        text: "private reasoning",
                        thought: true,
                        thoughtSignature: "private-signature"
                      },
                      %{text: text}
                    ]
                  },
                  finishReason: "STOP"
                }
              ]
            })

          if streaming,
            do: {"text/event-stream", "data: " <> payload <> "\n\n"},
            else: {"application/json", payload}
        end)

      {:ok, config} =
        Provider.new(
          api_key: "test-only",
          model: "google:gemini-3.5-flash-lite",
          streaming: streaming,
          generation_options: [base_url: url]
        )

      config = %{config | reply_strategy: strategy}

      request = %{
        ModelRequest.new([Message.user("Hello")], [], [], %{})
        | reply_protocol: :mode_message_v1
      }

      assert {:ok, response} = generate(config, request, streaming)
      assert response.text == text
      assert JSON.encode!(response.provider_replay) =~ "private-signature"
      refute inspect(response.provider_metadata) =~ "private reasoning"
      assistant = Message.assistant(response.text, [], response.provider_replay)
      {_, context, _} = Provider.prepare_request(config, %{request | messages: [assistant]})
      assert [%{role: :system}, %{reasoning_details: [_ | _]}] = context.messages
      refute JSON.encode!(response.provider_replay) =~ "Hello."
    end
  end

  @tag capture_log: true
  test "buffered and streamed private reasoning survives native tool continuation" do
    text =
      ~s({"type":"participant_message","participant_id":"agent","agent_mode":"listener","message":null})

    for streaming <- [false, true], strategy <- [:google_object, :portable_json] do
      url =
        DialogueWireServer.start(self(), fn body ->
          parts =
            if JSON.encode!(body) =~ "functionResponse" do
              [%{text: text}]
            else
              [
                %{
                  text: "private reasoning",
                  thought: true,
                  thoughtSignature: "reasoning-signature"
                },
                %{text: text},
                %{
                  functionCall: %{id: "lookup_1", name: "lookup", args: %{}},
                  thoughtSignature: "call-signature"
                }
              ]
            end

          payload =
            JSON.encode!(%{
              candidates: [%{content: %{role: "model", parts: parts}, finishReason: "STOP"}],
              usageMetadata: %{
                promptTokenCount: 20,
                candidatesTokenCount: 10,
                totalTokenCount: 30
              }
            })

          if streaming,
            do: {"text/event-stream", "data: " <> payload <> "\n\n"},
            else: {"application/json", payload}
        end)

      {:ok, config} =
        Provider.new(
          api_key: "test-only",
          model: "google:gemini-3.5-flash-lite",
          streaming: streaming,
          generation_options: [base_url: url]
        )

      config = %{config | reply_strategy: strategy}

      tool = %ModelTool{
        name: "lookup",
        description: "Lookup",
        input_schema: %{"type" => "object", "properties" => %{}}
      }

      messages = [Message.user("Look up the fixture")]
      request = %{ModelRequest.new(messages, [tool], [], %{}) | reply_protocol: :mode_message_v1}
      assert {:ok, first} = generate(config, request, streaming)
      assert first.text == text
      assert [call] = first.tool_calls
      assert call.id == "lookup_1"
      assert JSON.encode!(first.provider_replay) =~ "reasoning-signature"
      assert_receive {:encoded_request, first_body}

      assistant = Message.assistant(first.text, first.tool_calls, first.provider_replay)

      next = %{
        request
        | messages:
            messages ++
              [
                assistant,
                Message.tool(call, %{"result" => "found"}),
                Message.user("And what is two plus two?")
              ]
      }

      assert {:ok, final} = generate(config, next, streaming)
      assert final.tool_calls == []
      assert final.text == text
      assert_receive {:encoded_request, body}

      assert [initial, %{"role" => "model"}, %{"role" => "user", "parts" => folded}] =
               body["contents"]

      assert [^initial] = first_body["contents"]
      assert [%{"functionResponse" => _}, %{"text" => "And what is two plus two?"}] = folded
      encoded = JSON.encode!(body["contents"])
      assert encoded =~ "reasoning-signature"
      assert encoded =~ "call-signature"
      assert encoded =~ "functionResponse"
      parts = Enum.flat_map(body["contents"], & &1["parts"])

      assert [%{"functionCall" => function}] =
               Enum.filter(parts, &Map.has_key?(&1, "functionCall"))

      assert function == %{"name" => "lookup", "args" => %{}}

      assert [%{"functionResponse" => result}] =
               Enum.filter(parts, &Map.has_key?(&1, "functionResponse"))

      assert result == %{
               "name" => "lookup",
               "response" => %{"content" => ~s({"result":"found"})}
             }

      for changed <- [%{assistant | content: "redacted"}, %{assistant | tool_calls: []}] do
        assert_raise ArgumentError, fn ->
          Provider.prepare_request(config, %{request | messages: [changed]})
        end
      end

      changed_model = %{config.model | provider_model_id: "different-wire-model"}

      assert_raise ArgumentError, fn ->
        Provider.prepare_request(%{config | model: changed_model}, %{
          request
          | messages: [assistant]
        })
      end
    end
  end

  defp generate(config, request, true), do: Provider.stream(config, request, fn _ -> :ok end)
  defp generate(config, request, false), do: Provider.generate(config, request)
end
