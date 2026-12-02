defmodule Vxpipe.AgentRuntime.ToolRoundTest do
  alias Vxpipe.AgentRuntime.TestDialogue
  use ExUnit.Case, async: true

  alias Vxpipe.AgentRuntime.{
    ModelResponse,
    PendingInvocation,
    Result,
    Session,
    ToolCall,
    ToolDescriptor
  }

  for {mode, text, expected} <- [
        {:blocking, :speaker, "Checking."},
        {:non_blocking, :speaker, "Checking."},
        {:blocking, :listener, nil},
        {:blocking, "", nil},
        {:non_blocking, :oversized, nil},
        {:non_blocking, "not dialogue", nil},
        {:await_completion, :speaker, nil}
      ] do
    test "a host-settled #{mode} tool with #{inspect(text)} ends the structured request on acceptance" do
      mode = unquote(mode)

      text = mixed_text(unquote(text))

      session =
        start_session([tool_descriptor("check_balance", :balance, mode)],
          maximum_output_bytes: 512,
          model_provider: Vxpipe.AgentRuntime.TestStreamingModelProvider,
          history_mode: :host_settled,
          reply_protocol: :mode_message_v1
        )

      task = request(session, "Check", "mixed")
      release_pending_context("mixed", [])
      assert_receive {:model_stream_process, provider, _}

      {:ok, response} =
        ModelResponse.new(text: text, tool_calls: [tool_call("mixed-tool", "check_balance")])

      send(provider, {:test_stream_response, {:ok, response}})
      assert_submission(:balance, "mixed-tool", "mixed")

      assert {:ok, %Result{status: :completed, dialogue: %{message: unquote(expected)}}} =
               Task.await(task, 1500)

      refute_received {:pending_context_requested, _, _, _}
    end
  end

  for first_mode <- [:blocking, {:error, :rejected}] do
    test "structured batch corrects a rejection with first sibling #{inspect(first_mode)}" do
      tools = [
        tool_descriptor("check_balance", :balance, unquote(Macro.escape(first_mode))),
        tool_descriptor("check_credit", :credit, {:error, :saturated})
      ]

      session =
        start_session(tools,
          model_provider: Vxpipe.AgentRuntime.TestStreamingModelProvider,
          history_mode: :host_settled,
          reply_protocol: :mode_message_v1
        )

      task = request(session, "Check", "batch")
      release_pending_context("batch", [])
      assert_receive {:model_stream_process, provider, _}
      calls = [tool_call("first", "check_balance"), tool_call("second", "check_credit")]
      {:ok, response} = ModelResponse.new(text: "ignored", tool_calls: calls)
      send(provider, {:test_stream_response, {:ok, response}})
      assert_submission(:balance, "first", "batch")
      assert_submission(:credit, "second", "batch")
      release_pending_context("batch", [])
      assert_receive {:model_stream_process, _, correction}
      results = Enum.filter(correction.messages, &(&1.role == :tool))
      assert Enum.map(results, & &1.tool_call_id) == ["first", "second"]
      assert JSON.decode!(List.last(results).content)["status"] == "rejected"
      assert length(correction.tools) == 2

      {:ok, quiet} =
        ModelResponse.new(
          text:
            ~s({"type":"participant_message","participant_id":"agent","agent_mode":"listener","message":null})
        )

      send(provider, {:test_stream_response, {:ok, quiet}})
      assert {:ok, %Result{status: :completed, dialogue: %{message: nil}}} = Task.await(task)
      refute_received {:tool_submitted, _, _, _, _, _}
    end
  end

  test "native replay survives an actual tool acknowledgement and subsequent input" do
    session = start_session([tool_descriptor("check_balance", :balance, :non_blocking)])
    caller = request(session, "Check once", "replay_first")
    release_pending_context("replay_first", [])
    assert_receive {:model_provider_process, provider, _request}
    replay = %{"format" => "test_v1", "opaque" => "private-native-token"}
    call = tool_call("replay_call", "check_balance")

    assert {:ok, response} =
             ModelResponse.new(
               text: TestDialogue.speaker("Checking. "),
               tool_calls: [call],
               provider_replay: replay
             )

    send(provider, {:test_model_response, {:ok, response}})
    assert_submission(:balance, "replay_call", "replay_first")
    assert {:ok, %Result{dialogue: %{message: "Checking. "}}} = Task.await(caller)
    later = request(session, "Next", "replay_later")
    release_pending_context("replay_later", [])
    assert_receive {:model_provider_process, provider, captured}
    retained = Enum.find(captured.messages, &(&1.tool_calls == [call]))
    assert retained.provider_replay == replay
    reply_with_text(provider, "Later.")
    assert {:ok, %Result{status: :completed}} = Task.await(later)
  end

  test "commits accepted and rejected calls in provider order" do
    session =
      start_session([
        tool_descriptor("check_balance", :balance, :blocking),
        tool_descriptor("check_credit", :credit, {:error, :saturated})
      ])

    caller = request(session, "Check both", "req_tool_2")
    release_pending_context("req_tool_2", [])

    assert_receive {:model_provider_process, provider, _request}

    reply_with_tools(provider, "I will check both. ", [
      tool_call("tool_call_1", "check_balance"),
      tool_call("tool_call_2", "check_credit")
    ])

    assert_submission(:balance, "tool_call_1", "req_tool_2")
    assert_submission(:credit, "tool_call_2", "req_tool_2")

    pending_invocation = pending_invocation("tool_call_1", "check_balance", :blocking)
    release_pending_context("req_tool_2", [pending_invocation])

    assert_receive {:model_provider_process, second_provider, second_request}
    assert length(second_request.tools) == 2

    result_messages = Enum.filter(second_request.messages, &(&1.role == :tool))
    assert Enum.map(result_messages, & &1.tool_call_id) == ["tool_call_1", "tool_call_2"]

    assert Enum.map(result_messages, &JSON.decode!(&1.content)) == [
             %{"invocation_id" => "tool_call_1", "status" => "running"},
             %{"reason" => "saturated", "status" => "rejected"}
           ]

    reply_with_text(second_provider, "One is running and one is busy.")
    assert {:ok, %Result{status: :completed}} = Task.await(caller)
  end

  test "commits multiple accepted running results in provider order" do
    session =
      start_session([
        tool_descriptor("check_balance", :balance, :blocking),
        tool_descriptor("check_credit", :credit, :blocking)
      ])

    caller = request(session, "Check both", "req_tool_multiple")
    release_pending_context("req_tool_multiple", [])

    assert_receive {:model_provider_process, provider, _request}

    reply_with_tools(provider, "I will check both. ", [
      tool_call("tool_call_balance", "check_balance"),
      tool_call("tool_call_credit", "check_credit")
    ])

    assert_submission(:balance, "tool_call_balance", "req_tool_multiple")
    assert_submission(:credit, "tool_call_credit", "req_tool_multiple")

    pending_invocations = [
      pending_invocation("tool_call_balance", "check_balance", :blocking),
      pending_invocation("tool_call_credit", "check_credit", :blocking)
    ]

    assert {:ok, %Result{status: :completed}} = Task.await(caller)
    caller = request(session, "Next", "later")
    release_pending_context("later", pending_invocations)

    assert_receive {:model_provider_process, second_provider, second_request}
    assert length(second_request.tools) == 2

    result_messages = Enum.filter(second_request.messages, &(&1.role == :tool))

    assert Enum.map(result_messages, &{&1.tool_call_id, &1.name}) == [
             {"tool_call_balance", "check_balance"},
             {"tool_call_credit", "check_credit"}
           ]

    assert Enum.map(result_messages, &JSON.decode!(&1.content)) == [
             %{"invocation_id" => "tool_call_balance", "status" => "running"},
             %{"invocation_id" => "tool_call_credit", "status" => "running"}
           ]

    reply_with_text(second_provider, "Both checks are running.")
    assert {:ok, %Result{status: :completed}} = Task.await(caller)
  end

  defp start_session(tools, options \\ []) do
    start_supervised!(
      {Session,
       Keyword.merge(
         [
           instructions: "Be concise",
           model_provider: Vxpipe.AgentRuntime.TestModelProvider,
           model: %{mode: :scripted, test_owner: self()},
           tools: tools,
           executor: Vxpipe.AgentRuntime.TestExecutor,
           maximum_model_rounds: 2,
           pending_context_source:
             {Vxpipe.AgentRuntime.TestPendingContextSource, %{owner: self(), result: :block}},
           event_destination: self()
         ],
         options
       )}
    )
  end

  defp request(session, text, request_id) do
    Task.async(fn -> Session.request(session, text, %{request_id: request_id}) end)
  end

  defp release_pending_context(request_id, invocations) do
    assert_receive {:pending_context_requested, source, %{request_id: ^request_id}, 1_000}
    send(source, {:release, {:ok, invocations}})
  end

  defp reply_with_tools(provider, text, calls) do
    {:ok, response} = ModelResponse.new(text: text, tool_calls: calls)
    send(provider, {:test_model_response, {:ok, response}})
  end

  defp reply_with_text(provider, text) do
    {:ok, response} = ModelResponse.new(text: TestDialogue.speaker(text))
    send(provider, {:test_model_response, {:ok, response}})
  end

  defp assert_submission(identity, invocation_id, request_id) do
    assert_receive {:tool_submitted, executor, ^identity, %{"account_id" => "account_1"},
                    %{request_id: ^request_id}, ^invocation_id}

    refute executor == self()
  end

  defp pending_invocation(invocation_id, tool_name, conversation_mode) do
    {:ok, invocation} =
      PendingInvocation.new(
        invocation_id: invocation_id,
        tool_name: tool_name,
        status: :running,
        conversation_mode: conversation_mode,
        source_turn_id: "turn_1"
      )

    invocation
  end

  defp tool_call(invocation_id, name) do
    {:ok, call} =
      ToolCall.new(
        id: invocation_id,
        name: name,
        arguments: %{"account_id" => "account_1"}
      )

    call
  end

  defp tool_descriptor(name, identity, submission) do
    submission =
      case submission do
        mode when mode in [:blocking, :non_blocking, :await_completion] -> {:accepted, mode}
        {:error, _reason} = error -> error
      end

    {:ok, descriptor} =
      ToolDescriptor.new(
        name: name,
        description: "Check an account value",
        input_schema: %{
          "type" => "object",
          "properties" => %{"account_id" => %{"type" => "string"}},
          "required" => ["account_id"],
          "additionalProperties" => false
        },
        binding: %{test_owner: self(), identity: identity, submission: submission}
      )

    descriptor
  end

  defp mixed_text(text) do
    case text do
      :oversized ->
        JSON.encode!(%{
          "type" => "participant_message",
          "participant_id" => "agent",
          "agent_mode" => "speaker",
          "message" => String.duplicate("x", 1000)
        })

      role when is_atom(role) ->
        JSON.encode!(%{
          "type" => "participant_message",
          "participant_id" => "agent",
          "agent_mode" => Atom.to_string(role),
          "message" => "Checking."
        })

      other ->
        other
    end
  end
end
