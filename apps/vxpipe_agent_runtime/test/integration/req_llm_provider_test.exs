defmodule Vxpipe.AgentRuntime.Integration.ReqLLMProviderTest do
  use ExUnit.Case, async: false

  alias Vxpipe.AgentRuntime.{
    Message,
    ModelRequest,
    ModelResponse,
    ModelTool,
    PendingInvocation,
    Result,
    Session
  }

  alias Vxpipe.AgentRuntime.Provider.ReqLLM, as: Provider

  @moduletag :live_providers
  @moduletag :live_gemini

  @tag :tmp_dir
  test "Gemini completes a signed tool turn from saved Vxpipe history", %{tmp_dir: directory} do
    tool = %ModelTool{
      name: "get_reference",
      description: "Return the current reference code.",
      input_schema: %{"type" => "object", "properties" => %{}}
    }

    messages = [
      Message.user("Call get_reference once, then tell me the exact reference code it returned.")
    ]

    first = ModelRequest.new(messages, [tool], [], %{})
    assert {:ok, response} = Provider.stream(provider_config(), first, fn _ -> :ok end)
    assert [call] = response.tool_calls
    assert call.name == tool.name
    assert is_binary(call.provider_metadata[:thought_signature])
    reference = "VX-" <> Base.encode16(:crypto.strong_rand_bytes(4))

    history =
      messages ++
        [
          Message.assistant(response.text, [call], response.provider_replay),
          Message.tool(call, %{"reference" => reference})
        ]

    path = Path.join(directory, "history.etf")
    on_exit(fn -> File.rm(path) end)
    File.write!(path, :erlang.term_to_binary(history))
    saved = path |> File.read!() |> :erlang.binary_to_term([:safe])
    continuation = ModelRequest.new(saved, [tool], [], %{})
    assert {:ok, final} = Provider.stream(provider_config(), continuation, fn _ -> :ok end)
    assert final.tool_calls == []
    assert final.text =~ reference
  end

  test "Gemini accepts native running history, unrelated input and a later completion" do
    config = provider_config()

    tool = %ModelTool{
      name: "vxpipe_interop_value",
      description: "Return the fixed interoperability value requested by the caller.",
      input_schema: %{
        "type" => "object",
        "properties" => %{
          "value" => %{"type" => "string", "enum" => ["vxpipe"]}
        },
        "required" => ["value"],
        "additionalProperties" => false
      }
    }

    messages = [
      Message.system(
        "This is a tool protocol test. Always use the exact supplied tool when requested."
      ),
      Message.user("Call vxpipe_interop_value once with value vxpipe.", :caller)
    ]

    first_request = ModelRequest.new(messages, [tool], [], %{request_id: "interop_first"})

    assert {:ok, %ModelResponse{tool_calls: [call]} = first_response} =
             Provider.stream(config, first_request, &emit_delta("first", &1))

    assert call.name == "vxpipe_interop_value"
    assert call.arguments == %{"value" => "vxpipe"}

    {:ok, pending} =
      PendingInvocation.new(
        invocation_id: call.id,
        tool_name: call.name,
        status: :running,
        conversation_mode: :non_blocking,
        source_turn_id: "turn_interop"
      )

    continuation_messages =
      messages ++
        [
          Message.assistant(first_response.text, [call], first_response.provider_replay),
          Message.tool(call, %{"invocation_id" => call.id, "status" => "running"})
        ]

    continuation_request =
      ModelRequest.new(
        continuation_messages,
        [tool],
        [pending],
        %{request_id: "interop_continuation"}
      )

    {_model, projected, _options} = Provider.prepare_request(config, continuation_request)
    [system | _] = Elixir.ReqLLM.Context.to_list(projected)
    assert [%{text: system_text}] = system.content
    assert String.starts_with?(system_text, hd(messages).content)
    assert system_text =~ "participant_message"
    refute system_text =~ "pending_tool_invocations"

    assert {:ok, %ModelResponse{text: text, tool_calls: []} = continuation_response} =
             Provider.stream(config, continuation_request, &emit_delta("continuation", &1))

    assert String.trim(text) != ""
    assert map_size(first_response.usage) > 0 or map_size(continuation_response.usage) > 0
    assert_received {:provider_delta, "continuation", delta} when byte_size(delta) > 0

    unrelated_messages =
      continuation_messages ++
        [
          Message.assistant(text, [], continuation_response.provider_replay),
          Message.user("While that work is running, what is two plus two? Reply briefly.")
        ]

    unrelated =
      ModelRequest.new(unrelated_messages, [tool], [pending], %{request_id: "interop_unrelated"})

    assert {:ok, %ModelResponse{text: unrelated_text, tool_calls: []} = unrelated_response} =
             Provider.stream(config, unrelated, &emit_delta("unrelated", &1))

    assert unrelated_text =~ "4" or String.downcase(unrelated_text) =~ "four"

    completed_messages =
      unrelated_messages ++
        [
          Message.assistant(unrelated_text, [], unrelated_response.provider_replay),
          Message.user(
            "The test worker has completed vxpipe_interop_value with value vxpipe. Briefly report that result.",
            :engine
          )
        ]

    completed =
      ModelRequest.new(completed_messages, [tool], [], %{request_id: "interop_completed"})

    assert {:ok, %ModelResponse{text: completed_text, tool_calls: []}} =
             Provider.stream(config, completed, &emit_delta("completed", &1))

    assert completed_text =~ "vxpipe"
  end

  test "Gemini accepts a transfer allowlist with destination-specific arguments" do
    config = provider_config()

    transfer = %ModelTool{
      name: "transfer",
      description: "Transfer the caller to one permitted participant.",
      input_schema: %{
        "type" => "object",
        "properties" => %{
          "destination" => %{
            "type" => "string",
            "enum" => ["billing", "human-support"],
            "description" =>
              "Permitted destinations: billing (A billing specialist), human-support (Browser transfer destination)."
          },
          "reason" => %{
            "type" => "string",
            "minLength" => 1,
            "maxLength" => 1_024,
            "description" =>
              "Required for destination human-support. Explain why the caller is being transferred."
          }
        },
        "required" => ["destination"],
        "additionalProperties" => false
      }
    }

    request =
      ModelRequest.new(
        [
          Message.system(
            "Use the transfer tool when the caller asks for human support. Do not invent destinations."
          ),
          Message.user(
            "Transfer me to human support because I need help with my sample order.",
            :caller
          )
        ],
        [transfer],
        [],
        %{request_id: "interop_mixed_transfer"}
      )

    assert {:ok, %ModelResponse{tool_calls: [call]}} =
             Provider.stream(config, request, &emit_delta("mixed_transfer", &1))

    assert call.name == "transfer"
    assert %{"destination" => "human-support", "reason" => reason} = call.arguments
    assert is_binary(reason)
    assert String.trim(reason) != ""
  end

  test "cancelling a live provider stream leaves its session usable" do
    config = provider_config()

    session =
      start_supervised!(
        {Session,
         instructions: "Follow the caller's formatting request.",
         model_provider: Vxpipe.AgentRuntime.ObservedStreamProvider,
         model: {config, self()},
         tools: [],
         executor: nil,
         pending_context_source:
           {Vxpipe.AgentRuntime.TestPendingContextSource, %{owner: self(), result: {:ok, []}}},
         event_destination: self(),
         request_timeout_ms: 60_000}
      )

    cancelled =
      Task.async(fn ->
        Session.request(
          session,
          "Write the integers from 1 through 2000 in order, separated by commas.",
          %{request_id: "interop_cancel"}
        )
      end)

    assert_receive {:pending_context_requested, _source, %{request_id: "interop_cancel"}, 1_000}

    assert_receive {:provider_stream_delta, "interop_cancel"}, 30_000
    assert :ok = Session.cancel(session)

    assert {:ok, %Result{status: :cancelled}} = Task.await(cancelled, 5_000)
    assert Session.status(session) == :idle

    next_request =
      Task.async(fn ->
        Session.request(session, "Reply with exactly READY.", %{
          request_id: "interop_after_cancel"
        })
      end)

    assert_receive {:pending_context_requested, _source, %{request_id: "interop_after_cancel"},
                    1_000}

    assert {:ok, %Result{status: :completed, dialogue: %{agent_mode: :speaker, message: output}}} =
             Task.await(next_request, 30_000)

    assert String.trim(output) != ""
  end

  defp provider_config do
    assert {:ok, config} =
             Provider.new(
               api_key: System.fetch_env!("GEMINI_API_KEY"),
               model: "google:" <> Vxpipe.Providers.LiveModels.llm("google").model,
               streaming: true
             )

    config
  end

  defp emit_delta(round, text) do
    send(self(), {:provider_delta, round, text})
    :ok
  end
end
