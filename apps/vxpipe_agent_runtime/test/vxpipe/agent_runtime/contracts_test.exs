defmodule Vxpipe.AgentRuntime.ContractsTest do
  use ExUnit.Case, async: true

  alias Vxpipe.AgentRuntime.{
    Event,
    Executor,
    ModelResponse,
    PendingInvocation,
    Request,
    Result,
    ToolCall,
    ToolDescriptor
  }

  test "defines a submit-only host executor contract" do
    callbacks = Executor.behaviour_info(:callbacks)

    assert {:submit, 4} in callbacks
    refute {:execute, 4} in callbacks
  end

  test "constructs a payload-free pending invocation projection" do
    assert {:ok, invocation} =
             PendingInvocation.new(
               invocation_id: "tool_call_1",
               tool_name: "check_balance",
               status: :running,
               conversation_mode: :non_blocking,
               source_turn_id: "turn_1"
             )

    assert invocation.invocation_id == "tool_call_1"
    assert invocation.conversation_mode == :non_blocking

    assert {:error, :invalid_status} =
             PendingInvocation.new(
               invocation_id: "tool_call_1",
               tool_name: "check_balance",
               status: :completed,
               conversation_mode: :blocking,
               source_turn_id: "turn_1"
             )
  end

  test "represents mixed model text and complete tool calls without inspecting payloads" do
    assert {:ok, call} =
             ToolCall.new(
               id: "tool_call_1",
               name: "lookup_order",
               arguments: %{"order_id" => "order_1"},
               provider_metadata: %{opaque: "provider-private"}
             )

    assert {:ok, response} = ModelResponse.new(text: "I will check.", tool_calls: [call])
    assert response.text == "I will check."
    assert response.tool_calls == [call]
    refute inspect(call) =~ "order_1"
    refute inspect(call) =~ "provider-private"
    refute inspect(response) =~ "I will check"

    assert {:error, :empty_response} = ModelResponse.new(text: "", tool_calls: [])

    assert {:error, :invalid_tool_call} =
             ToolCall.new(id: "", name: "lookup_order", arguments: %{})
  end

  test "builds a tool descriptor while keeping its private binding out of inspection" do
    binding = %{credential: "not-model-visible", operation: "lookup_order"}

    assert {:ok, descriptor} =
             ToolDescriptor.new(
               name: "lookup_order",
               description: "Look up an order",
               input_schema: %{
                 "type" => "object",
                 "properties" => %{"order_id" => %{"type" => "string"}},
                 "required" => ["order_id"]
               },
               binding: binding
             )

    assert descriptor.name == "lookup_order"
    assert descriptor.binding == binding
    refute inspect(descriptor) =~ "not-model-visible"
  end

  test "rejects malformed tool descriptors at construction" do
    assert {:error, :invalid_name} =
             ToolDescriptor.new(
               name: "",
               description: "Invalid",
               input_schema: %{"type" => "object"},
               binding: :private
             )

    assert {:error, :invalid_input_schema} =
             ToolDescriptor.new(
               name: "lookup_order",
               description: "Invalid",
               input_schema: %{"type" => "not-a-json-schema-type"},
               binding: :private
             )
  end

  test "constructs bounded request, result, and event values" do
    assert {:ok, request} = Request.new("hello", %{request_id: "req_1"})
    assert request.input == "hello"
    assert request.correlation == %{request_id: "req_1"}

    dialogue = %Vxpipe.AgentRuntime.Dialogue{agent_mode: :speaker, message: "hi"}

    assert %Result{status: :completed, dialogue: ^dialogue, correlation: %{request_id: "req_1"}} =
             Result.completed(dialogue, request.correlation)

    assert %Event{kind: :request_started, correlation: %{request_id: "req_1"}, data: %{}} =
             Event.new(:request_started, request.correlation)

    assert {:error, :input_too_large} =
             Request.new(String.duplicate("x", 17), %{}, max_input_bytes: 16)
  end
end
