defmodule Vxpipe.CallEngine.AgentActivationProtocolTest do
  use ExUnit.Case, async: true

  alias Vxpipe.AgentRuntime.{ModelContextCompactor, Protocol}
  alias Vxpipe.CallEngine.AgentActivation.RuntimeGraph
  alias Vxpipe.CallEngine.Usage.ProviderContext

  test "publication instructions never make malformed explicit compactor state valid" do
    {:ok, protocol} = Protocol.capture()
    options = options(protocol, {ModelContextCompactor, :invalid})

    assert {:error, :invalid_configuration} =
             RuntimeGraph.children(Keyword.delete(options, :agent_protocol))

    assert {:error, :invalid_configuration} = RuntimeGraph.children(options)
  end

  test "publication summary instructions are pinned by the runtime owner" do
    {:ok, protocol} = Protocol.capture()
    text = "Publication-specific summary instructions"

    prompt = %{
      "text" => text,
      "revision" => :crypto.hash(:sha256, text) |> Base.encode16(case: :lower)
    }

    protocol = put_in(protocol, ["prompts", "conversation_summary"], prompt)

    state = %{
      model_provider: Vxpipe.CallEngine.TestAgentRuntimeModelProvider,
      model: %{owner: self()}
    }

    activation =
      start_supervised!(
        {Vxpipe.CallEngine.AgentActivationSupervisor,
         options(protocol, {ModelContextCompactor, state})}
      )

    %{session: session} = Vxpipe.CallEngine.AgentActivationSupervisor.children(activation)
    config = :sys.get_state(session).configuration
    assert config.reply_protocol == :mode_message_v1
    assert {ModelContextCompactor, pinned} = config.context_preparation.compactor
    assert pinned.summary_prompt.text == text
    assert config.instructions =~ protocol["prompts"]["llm_dialogue"]["text"]
    assert config.instructions =~ ~s(Current agent participant_id: "agent".)
  end

  test "activation rejects malformed known-version publication bundles" do
    {:ok, snapshot} = Protocol.capture()

    state = %{
      model_provider: Vxpipe.CallEngine.TestAgentRuntimeModelProvider,
      model: %{owner: self()}
    }

    for invalid <- [
          put_in(snapshot, ["prompts", "llm_dialogue", "revision"], String.duplicate("0", 64)),
          update_in(snapshot, ["prompts"], &Map.delete(&1, "llm_dialogue")),
          Map.put(snapshot, "unrecognized", true),
          put_in(snapshot, ["prompts", "shared"], %{"unexpected" => "value"})
        ] do
      assert {:error, :invalid_configuration} =
               RuntimeGraph.children(options(invalid, {ModelContextCompactor, state}))
    end
  end

  test "a stored legacy bundle starts with the current dialogue and participant identity" do
    {:ok, modern} = Protocol.capture()
    protocol = Map.put(modern, "version", "legacy")

    state = %{
      model_provider: Vxpipe.CallEngine.TestAgentRuntimeModelProvider,
      model: %{owner: self()}
    }

    activation =
      start_supervised!(
        {Vxpipe.CallEngine.AgentActivationSupervisor,
         options(protocol, {ModelContextCompactor, state})}
      )

    %{session: session} = Vxpipe.CallEngine.AgentActivationSupervisor.children(activation)
    config = :sys.get_state(session).configuration
    assert config.reply_protocol == :mode_message_v1
    assert {:ok, shared} = Vxpipe.AgentRuntime.Prompt.load(:shared)
    assert config.instructions =~ shared.text
    assert config.instructions =~ modern["prompts"]["llm_dialogue"]["text"]
    assert config.instructions =~ ~s(Current agent participant_id: "agent".)
  end

  test "direct activation accepts native idle for historical LLM snapshots" do
    {:ok, modern} = Vxpipe.CallEngine.AgentProtocol.capture()
    legacy = Map.put(modern, "version", "legacy")

    state = %{
      model_provider: Vxpipe.CallEngine.TestAgentRuntimeModelProvider,
      model: %{owner: self()}
    }

    binding = %Vxpipe.CallEngine.ResolvedCallPlan.ToolBinding{
      name: "idle",
      type: :platform,
      conversation_mode: :non_blocking,
      action: Vxpipe.CallEngine.Tool.Idle,
      remote: nil
    }

    modern_options =
      options(modern, {ModelContextCompactor, state}) |> Keyword.put(:tools, %{"idle" => binding})

    assert {:ok, _children} = RuntimeGraph.children(modern_options)

    for protocol <- [nil, legacy] do
      assert {:ok, _children} =
               RuntimeGraph.children(Keyword.put(modern_options, :agent_protocol, protocol))
    end
  end

  test "a malformed guardrails configuration prevents building the activation" do
    {:ok, protocol} = Protocol.capture()

    options =
      Keyword.put(options(protocol, {ModelContextCompactor, %{}}), :context_compaction, false)

    assert {:ok, _children} = RuntimeGraph.children(options)
    settings = Keyword.put(options, :guardrails, adapter: fn _ -> :unused end)
    assert {:error, :invalid_configuration} = RuntimeGraph.children(settings)
  end

  test "an activation with configured checks owns a reachable Guardrails service" do
    {:ok, protocol} = Protocol.capture()
    settings = options(protocol, {ModelContextCompactor, %{}})

    {:ok, policy} =
      Vxpipe.CallEngine.CallSpec.Guardrails.new(
        %{
          "before_turn" => [
            %{"id" => "scope", "question" => "In scope?", "required_answer" => "yes"}
          ]
        },
        []
      )

    adapter = fn _request -> {:ok, %{scores: %{"scope" => 1}}} end

    activation =
      start_supervised!(
        {Vxpipe.CallEngine.AgentActivationSupervisor,
         Keyword.merge(settings,
           context_compaction: false,
           guardrails: [policy: policy, adapter: adapter]
         )}
      )

    assert %{guardrails: service} =
             Vxpipe.CallEngine.AgentActivationSupervisor.children(activation)

    assert :passed =
             Vxpipe.CallEngine.Guardrails.Participant.check(
               service,
               :before_turn,
               "turn",
               %{},
               System.monotonic_time(:millisecond) + 500
             )
  end

  defp options(protocol, compactor) do
    {:ok, usage} =
      ProviderContext.new(name: "test", integration_id: "test-model", model: "test:scripted")

    [
      activation_id: "protocol-#{System.unique_integer([:positive])}",
      agent_participant_id: "agent",
      call_id: "call",
      owner: self(),
      system_prompt: "Authored",
      tools: %{},
      variable_binding: nil,
      history_mode: :host_settled,
      agent_protocol: protocol,
      model_provider: Vxpipe.CallEngine.TestAgentRuntimeModelProvider,
      model: %{owner: self()},
      provider: :test,
      usage_provider: usage,
      tool_invocation_timeout_ms: 1000,
      maximum_completed_requests: 4,
      maximum_tool_invocations: 2,
      maximum_output_bytes: 65_536,
      maximum_pending_requests: 2,
      maximum_tool_result_bytes: 4096,
      request_timeout_ms: 1000,
      context_compaction: [
        enabled: true,
        context_window_tokens: 1000,
        output_reserve_tokens: 100,
        compactor: compactor
      ]
    ]
  end
end
