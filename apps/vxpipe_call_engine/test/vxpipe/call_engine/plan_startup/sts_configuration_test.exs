defmodule Vxpipe.CallEngine.PlanStartup.STSConfigurationTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.PlanStartup.SpeechToSpeechActivation
  alias Vxpipe.CallEngine.ResolvedCallPlan.ToolBinding
  alias Vxpipe.CallEngine.SpeechToSpeechRuntime
  alias Vxpipe.CallEngine.STSContextTool
  alias Vxpipe.Providers.Google.{STS, STSSession}
  alias Vxpipe.Providers.OpenAI.{GPTLive, GPTLiveSession}
  alias Vxpipe.Providers.ElevenLabs.RealtimeSession

  test "native STS startup rejects the LLM-only idle operation even without publication validation" do
    idle = %ToolBinding{
      name: "idle",
      type: :platform,
      conversation_mode: :non_blocking,
      action: Vxpipe.CallEngine.Tool.Idle,
      remote: nil
    }

    receiver = %{participant() | tools: %{"idle" => idle}}
    assert {:error, :invalid_configuration} = SpeechToSpeechActivation.resolve(nil, receiver, [])

    assert {:error, :invalid_configuration} =
             SpeechToSpeechActivation.registry(nil, receiver, [], self())
  end

  test "a pinned STS profile composes shared instructions and retains native provider declarations" do
    {:ok, protocol} = Vxpipe.AgentRuntime.Protocol.capture()

    assert {:ok, activation, _registry} =
             SpeechToSpeechActivation.resolve(%{agent_protocol: protocol}, participant(), [])

    assert {:ok, shared} = Vxpipe.AgentRuntime.Prompt.load(:shared)
    assert activation.system_prompt == shared.text <> "\n\nprivate-prompt-marker"

    refute activation.system_prompt =~ protocol["prompts"]["llm_dialogue"]["text"]

    assert {:ok, {STSSession, _public}, private} =
             SpeechToSpeechRuntime.provider(
               {STSSession, [api_key: "synthetic-sts-secret"]},
               [],
               activation
             )

    config = Keyword.fetch!(private, :config)
    assert config.system_prompt == activation.system_prompt
    assert config.tools == [declaration()]
  end

  test "native activation retains the text tool registry contract outside provider configuration" do
    plan = %{tenant_id: "tenant", room_id: "room"}

    receiver =
      participant()
      |> Map.merge(%{
        participant_id: "agent",
        activation_id: "activation",
        variable_permissions: %{grants: %{"private-section" => :read}}
      })

    options = [call_variables: self(), incarnation_id: "incarnation"]

    assert {:ok, activation, registry} =
             SpeechToSpeechActivation.resolve(plan, receiver, options)

    assert {:ok, variables} =
             Vxpipe.CallEngine.PlanStartup.AgentActivation.variable_binding(
               plan,
               receiver,
               options
             )

    assert {:ok, descriptors} =
             Vxpipe.CallEngine.AgentRuntime.ToolDescriptors.compile(receiver.tools, variables)

    assert {:ok, text_registry} = Vxpipe.AgentRuntime.ToolRegistry.new(descriptors)

    for {name, arguments} <- [
          {"echo_context", %{}},
          {"read_variables", %{"sections" => ["private-section"]}}
        ] do
      assert {:ok, native} = Vxpipe.AgentRuntime.ToolRegistry.resolve(registry, name, arguments)

      assert {:ok, text} =
               Vxpipe.AgentRuntime.ToolRegistry.resolve(text_registry, name, arguments)

      assert native.binding == text.binding
    end

    for candidate <- [registry, text_registry] do
      assert {:error, :invalid_arguments} =
               Vxpipe.AgentRuntime.ToolRegistry.resolve(candidate, "echo_context", %{
                 "extra" => true
               })

      assert {:error, :unknown_tool} =
               Vxpipe.AgentRuntime.ToolRegistry.resolve(candidate, "update_variable", %{})
    end

    assert Enum.map(activation.tools, & &1.name) == ["echo_context", "read_variables"]

    assert {:ok, {_provider, public}, private} =
             SpeechToSpeechRuntime.provider(
               {Vxpipe.Providers.MorseCode.STSSession, []},
               [],
               activation
             )

    for value <- [activation, public, private] do
      encoded = :erlang.term_to_binary(value)
      refute encoded =~ "private-section"
      refute encoded =~ "InvocationBinding"
      refute encoded =~ "compiled_schema"
    end

    refute inspect(registry) =~ "private-section"
  end

  test "ElevenLabs activation privately binds the saved key, prompt and authorized tools" do
    options = [api_key: "synthetic-elevenlabs-secret"]
    assert {:ok, ^options} = SpeechToSpeechRuntime.configure(RealtimeSession, options)
    assert {:ok, activation, _registry} = SpeechToSpeechActivation.resolve(nil, participant(), [])

    assert {:ok, {RealtimeSession, public}, private} =
             SpeechToSpeechRuntime.provider({RealtimeSession, options}, [], activation)

    assert public == [model: "eleven_realtime_v1_mini", voice: "brian", turn_control: "provider"]
    assert {:ok, descriptor} = RealtimeSession.configure(public)
    assert descriptor.response_start?
    config = Keyword.fetch!(private, :config)
    assert config.api_key == "synthetic-elevenlabs-secret"
    assert {:ok, shared} = Vxpipe.AgentRuntime.Prompt.load(:shared)
    assert config.system_prompt == shared.text <> "\n\nprivate-prompt-marker"
    assert config.tools == [declaration()]

    for visible <- [public, descriptor, activation, private, config] do
      refute inspect(visible) =~ "synthetic-elevenlabs-secret"
      refute inspect(visible) =~ "private-prompt-marker"
      refute inspect(visible) =~ "Return public invocation identity"
    end

    refute :erlang.term_to_binary(public) =~ "api_key"
    refute :erlang.term_to_binary(config.tools) =~ "compiled_schema"
  end

  test "ElevenLabs session setup includes the participant's fixed first message privately" do
    greeting = "Welcome to Northfield Garden Supply. What can I help you find?"
    receiver = Map.merge(participant(), %{first_message: :fixed, first_message_text: greeting})
    assert {:ok, activation, _registry} = SpeechToSpeechActivation.resolve(nil, receiver, [])

    assert {:ok, {RealtimeSession, public}, private} =
             SpeechToSpeechRuntime.provider(
               {RealtimeSession, [api_key: "synthetic"]},
               [],
               activation
             )

    config = Keyword.fetch!(private, :config)
    instructions = Vxpipe.Providers.ElevenLabs.Realtime.session(config)["instructions"]
    assert instructions =~ activation.system_prompt
    assert instructions =~ greeting
    refute :erlang.term_to_binary(public) =~ greeting
    refute inspect(config) =~ greeting
  end

  test "ElevenLabs rejects private overrides and transport settings outside private startup" do
    assert {:ok, activation, _registry} = SpeechToSpeechActivation.resolve(nil, participant(), [])

    for options <- [
          [api_key: ""],
          [api_key: "synthetic", turn_control: "external"],
          [api_key: "synthetic", vad: true]
        ] do
      assert {:error, :invalid_configuration} =
               SpeechToSpeechRuntime.configure(RealtimeSession, options)
    end

    for options <- [
          [api_key: "synthetic", tools: []],
          [api_key: "synthetic", system_prompt: "override"]
        ] do
      assert {:error, :invalid_configuration} =
               SpeechToSpeechRuntime.provider({RealtimeSession, options}, [], activation)
    end

    for settings <- [[wire_module: :unsupported], [transport: :unsupported]] do
      assert {:error, :invalid_configuration} =
               SpeechToSpeechRuntime.provider(
                 {RealtimeSession, [api_key: "synthetic"]},
                 settings,
                 activation
               )
    end
  end

  test "OpenAI activation keeps tenant auth, prompt and tools private" do
    options = [api_key: "synthetic-openai-secret", backend_model: "gpt-5.6-luna"]
    assert {:ok, ^options} = SpeechToSpeechRuntime.configure(GPTLiveSession, options)
    assert {:ok, activation, _registry} = SpeechToSpeechActivation.resolve(nil, participant(), [])

    assert {:ok, {GPTLiveSession, public}, private} =
             SpeechToSpeechRuntime.provider({GPTLiveSession, options}, [], activation)

    refute Keyword.has_key?(public, :api_key)
    assert {:ok, _descriptor} = GPTLiveSession.configure(public)
    config = Keyword.fetch!(private, :config)
    start = GPTLive.start(config, [])
    assert {:ok, shared} = Vxpipe.AgentRuntime.Prompt.load(:shared)
    assert start["session"]["instructions"] == shared.text <> "\n\nprivate-prompt-marker"

    assert [%{"type" => "function", "name" => "echo_context"}] =
             Enum.map(
               start["session"]["delegation"]["responses"]["tools"],
               &Map.take(&1, ["type", "name"])
             )

    for visible <- [public, private, config] do
      refute inspect(visible) =~ "synthetic-openai-secret"
      refute inspect(visible) =~ "private-prompt-marker"
    end
  end

  test "authenticated provider resolution validates private options before the public/private split" do
    options = [api_key: "synthetic-private-key", model: "gemini-3.8-live"]
    assert {:ok, ^options} = SpeechToSpeechRuntime.configure(STSSession, options)

    assert {:error, :invalid_configuration} =
             SpeechToSpeechRuntime.configure(STSSession, api_key: "")

    assert {:ok, activation, _registry} = SpeechToSpeechActivation.resolve(nil, participant(), [])

    assert {:ok, {_provider, public}, private} =
             SpeechToSpeechRuntime.provider({STSSession, options}, [], activation)

    refute Keyword.has_key?(public, :api_key)
    assert Keyword.fetch!(private, :config).api_key == "synthetic-private-key"
  end

  test "activation carries only the pinned prompt and authorized model-visible tools privately" do
    participant = participant()
    assert {:ok, activation, _registry} = SpeechToSpeechActivation.resolve(nil, participant, [])

    assert {:ok, {STSSession, public}, private} =
             SpeechToSpeechRuntime.provider(
               {STSSession, [api_key: "synthetic-private-key"]},
               [],
               activation
             )

    config = Keyword.fetch!(private, :config)
    setup = STS.setup(config)["setup"]
    assert setup["systemInstruction"] == %{"parts" => [%{"text" => activation.system_prompt}]}
    assert setup["tools"] == [%{"functionDeclarations" => [declaration()]}]
    assert {:ok, descriptor} = STSSession.configure(public)

    for visible <- [public, descriptor, activation, config, private] do
      refute inspect(visible) =~ "private-prompt-marker"
      refute inspect(visible) =~ "Return public invocation identity"
      refute inspect(visible) =~ "synthetic-private-key"
    end

    refute JSON.encode!(setup) =~ "handler"
    refute JSON.encode!(setup) =~ "compiled_schema"
  end

  test "invalid bindings and unavailable variable activation fail explicitly" do
    receiver = participant()
    bad = %{receiver | tools: %{"unapproved_alias" => receiver.tools["echo_context"]}}
    assert {:error, :invalid_configuration} = SpeechToSpeechActivation.resolve(nil, bad, [])
    bad = %{receiver | variable_permissions: %{grants: %{"private" => :read}}}
    assert {:error, :invalid_configuration} = SpeechToSpeechActivation.resolve(nil, bad, [])
  end

  test "empty allowlist stays empty and malformed or oversized prompt is rejected" do
    receiver = %{participant() | tools: %{}}
    assert {:ok, activation, _registry} = SpeechToSpeechActivation.resolve(nil, receiver, [])

    assert {:ok, {_module, _public}, private} =
             SpeechToSpeechRuntime.provider({STSSession, [api_key: "synthetic"]}, [], activation)

    assert STS.setup(Keyword.fetch!(private, :config))["setup"]["tools"] == []

    for prompt <- [nil, 42, <<255>>, String.duplicate("x", 65_537)] do
      assert {:error, :invalid_configuration} =
               SpeechToSpeechActivation.resolve(nil, %{receiver | prompt: prompt}, [])
    end
  end

  test "variable permission resolution advertises only the permitted actions" do
    plan = %{tenant_id: "tenant", room_id: "room"}

    receiver =
      participant()
      |> Map.merge(%{
        participant_id: "agent",
        activation_id: "activation",
        variable_permissions: %{grants: %{"private-section" => :read}}
      })

    options = [call_variables: self(), incarnation_id: "incarnation"]

    assert {:ok, activation, _registry} =
             SpeechToSpeechActivation.resolve(plan, receiver, options)

    assert Enum.map(activation.tools, & &1.name) == ["echo_context", "read_variables"]

    assert {:ok, {_provider, _public}, private} =
             SpeechToSpeechRuntime.provider({STSSession, [api_key: "synthetic"]}, [], activation)

    [group] = STS.setup(Keyword.fetch!(private, :config))["setup"]["tools"]
    [echo, read] = group["functionDeclarations"]
    assert echo == declaration()

    assert read["parametersJsonSchema"] ==
             Vxpipe.CallEngine.Tool.ReadVariables.definition().parameters

    refute inspect(private) =~ "private-section"
    refute JSON.encode!(group) =~ "private-section"
    refute JSON.encode!(group) =~ "update_variable"
  end

  test "remote schema preparation does not create an executable registry without its owner" do
    {_catalog, remote} = Vxpipe.CallEngine.RemoteMCPFixture.binding!(self(), self(), "private")
    receiver = %{participant() | tools: %{"customer_lookup" => remote}}
    assert {:ok, activation, nil} = SpeechToSpeechActivation.resolve(nil, receiver, [])
    assert [%{name: "customer_lookup", input_schema: schema}] = activation.tools
    assert schema == remote.remote.input_schema
    refute JSON.encode!(activation.tools) =~ "private"

    assert Enum.all?(
             activation.tools,
             &(Enum.sort(Map.keys(&1)) == [:description, :input_schema, :name])
           )
  end

  test "unsupported overrides fail without leaking configuration" do
    assert {:ok, activation, _registry} = SpeechToSpeechActivation.resolve(nil, participant(), [])

    for options <- [
          [api_key: "synthetic", tools: []],
          [api_key: "synthetic", system_prompt: "override"]
        ] do
      assert {:error, :invalid_configuration} =
               SpeechToSpeechRuntime.provider({STSSession, options}, [], activation)
    end

    for settings <- [[wire_module: :unsupported], [transport: :unsupported]] do
      assert {:error, :invalid_configuration} =
               SpeechToSpeechRuntime.provider(
                 {STSSession, [api_key: "synthetic"]},
                 settings,
                 activation
               )
    end
  end

  defp participant do
    %{
      prompt: "private-prompt-marker",
      variable_permissions: %{grants: %{}},
      tools: %{
        "echo_context" => %ToolBinding{
          name: "echo_context",
          type: :host,
          conversation_mode: :blocking,
          action: STSContextTool
        }
      }
    }
  end

  defp declaration do
    definition = STSContextTool.definition()

    %{
      "name" => definition.name,
      "description" => definition.description,
      "parametersJsonSchema" => definition.parameters
    }
  end
end
