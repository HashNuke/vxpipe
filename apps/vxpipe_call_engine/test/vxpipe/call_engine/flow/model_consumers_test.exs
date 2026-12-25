defmodule Vxpipe.CallEngine.Flow.ModelConsumersTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.{CallInvocation, FlowDefinition, FlowDefinitionCompiler}
  alias Vxpipe.CallEngine.Flow.CapabilityRequirements

  test "inherited and explicit agent types resolve only the active response path" do
    for mode <- [nil, "llm", "speech_to_speech"] do
      source = flow_source()

      agent = %{
        type: "agent",
        prompt: "Help.",
        capabilities: %{speech_to_speech: %{provider: "morse", model: "morse-duplex"}}
      }

      agent = if mode, do: Map.put(agent, :model_type, mode), else: agent
      source = put_in(source, [:participants, "agent"], agent)
      assert {:ok, flow} = FlowDefinition.new(source, resource_id: "flow", revision: 1)
      assert flow.participants["agent"].capabilities.speech_to_speech.model == "morse-duplex"

      assert {:ok, invocation} =
               CallInvocation.new(%{flow: %{id: "flow", revision: 1}, transport: %{type: "web"}},
                 tenant_id: "tenant",
                 actor_id: "actor"
               )

      assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})
      caps = plan.participants["agent"].capabilities

      if mode == "speech_to_speech" do
        assert caps.speech_to_speech.model == "morse-duplex"
        assert is_nil(caps.text_to_speech) and is_nil(caps.model_inference)
      else
        assert caps.text_to_speech.model == "morse"
        assert caps.model_inference.model == "test"
        assert is_nil(caps.speech_to_speech)
      end
    end
  end

  test "enumerates consumer identity, required missing selections and their editable paths" do
    source =
      update_in(flow_source(), [:defaults, :capabilities], &Map.delete(&1, :text_to_speech))

    assert {:ok, flow} = FlowDefinition.new(source, resource_id: "flow", revision: 1)
    uses = CapabilityRequirements.consumers(flow)

    assert Enum.any?(
             uses,
             &match?(
               %{
                 owner: "agent",
                 purpose: :agent_reply,
                 kind: :text_to_speech,
                 status: :required,
                 selection: nil,
                 path: ["defaults", "capabilities", "text_to_speech"]
               },
               &1
             )
           )

    assert Enum.any?(
             uses,
             &match?(%{owner: "caller", kind: :speech_to_text, status: :required}, &1)
           )

    refute Enum.any?(uses, &(&1.owner == "agent" and &1.kind == :speech_to_speech))
  end

  test "incomplete agent paths are editable in source and rejected at compilation and preparation" do
    source =
      update_in(flow_source(), [:defaults, :capabilities], &Map.delete(&1, :text_to_speech))

    assert {:ok, flow} = FlowDefinition.new(source, resource_id: "flow", revision: 1)

    assert {:ok, invocation} =
             CallInvocation.new(%{flow: %{id: "flow", revision: 1}, transport: %{type: "web"}},
               tenant_id: "tenant",
               actor_id: "actor"
             )

    assert {:error, %{details: %{"path" => ["defaults", "capabilities", "text_to_speech"]}}} =
             FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})

    assert {:ok, complete} = FlowDefinition.new(flow_source(), resource_id: "flow", revision: 1)
    assert {:ok, plan} = FlowDefinitionCompiler.compile(complete, invocation, %{host_tools: %{}})
    agent = plan.participants["agent"]
    incomplete = %{agent | capabilities: %{agent.capabilities | text_to_speech: nil}}
    plan = %{plan | participants: Map.put(plan.participants, "agent", incomplete)}

    assert {:error,
            %{details: %{"path" => ["participants", "agent", "capabilities", "text_to_speech"]}}} =
             Vxpipe.CallEngine.PlanStartup.validate(plan, [])
  end

  test "an unused Decisions selection stays in editable source and out of the call plan" do
    source =
      put_in(flow_source(), [:defaults, :capabilities, :decisions], %{
        provider: "fixture",
        model: "fixture"
      })

    assert {:ok, flow} = FlowDefinition.new(source, resource_id: "flow", revision: 1)
    assert flow.default_capabilities.decisions.model == "fixture"

    assert {:ok, invocation} =
             CallInvocation.new(%{flow: %{id: "flow", revision: 1}, transport: %{type: "web"}},
               tenant_id: "t",
               actor_id: "a"
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})
    assert is_nil(plan.decisions)
  end

  test "a supplied native plan rejects turn guardrails even if it supplies Decisions" do
    source = put_in(flow_source(), [:defaults, :model_type], "speech_to_speech")
    assert {:ok, flow} = FlowDefinition.new(source, resource_id: "flow", revision: 1)

    assert {:ok, invocation} =
             CallInvocation.new(%{flow: %{id: "flow", revision: 1}, transport: %{type: "web"}},
               tenant_id: "t",
               actor_id: "a"
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})

    guarded_source =
      flow_source()
      |> put_in([:participants, "agent", :guardrails], %{
        after_turn: [
          %{id: "relevant", question: "Was the reply relevant?", required_answer: "yes"}
        ]
      })
      |> put_in([:defaults, :capabilities, :decisions], %{provider: "fixture", model: "fixture"})

    assert {:ok, guarded} = FlowDefinition.new(guarded_source, resource_id: "flow", revision: 1)
    actor = %{plan.participants["agent"] | guardrails: guarded.participants["agent"].guardrails}

    plan = %{
      plan
      | decisions: guarded.default_capabilities.decisions,
        participants: Map.put(plan.participants, "agent", actor)
    }

    assert {:error,
            %{details: %{"path" => ["participants", "agent", "guardrails", "after_turn"]}}} =
             Vxpipe.CallEngine.PlanStartup.validate(plan, [])
  end

  test "idle continuation shares the text path even when the idle tool is absent" do
    assert {:ok, flow} = FlowDefinition.new(flow_source(), resource_id: "flow", revision: 1)
    uses = CapabilityRequirements.consumers(flow)

    assert for(
             %{owner: "agent", status: :shared, purpose: :caller_idle} = use <- uses,
             do: {use.kind, use.path}
           ) == [
             {:model_inference, ["defaults", "capabilities", "model_inference"]},
             {:text_to_speech, ["defaults", "capabilities", "text_to_speech"]}
           ]
  end

  test "human handoff recovery shares the source voice only on a transfer to staff" do
    source =
      flow_source()
      |> put_in([:participants, "staff"], %{
        type: "human",
        description: "Support specialist",
        connection: %{service: "web", mode: "receive", admission: "transfer"}
      })
      |> put_in([:participants, "other"], %{type: "agent", prompt: "Help."})

    for {target, expected} <- [
          {"other", []},
          {"staff", [["defaults", "capabilities", "text_to_speech"]]}
        ] do
      input = put_in(source, [:participants, "agent", :transfers], [target])
      assert {:ok, flow} = FlowDefinition.new(input, resource_id: "flow", revision: 1)

      assert for(
               %{owner: "agent", purpose: :transfer_recovery, status: :shared} = use <-
                 CapabilityRequirements.consumers(flow),
               do: use.path
             ) == expected
    end
  end

  test "a supplied plan may only start the effective response family" do
    assert {:ok, flow} = FlowDefinition.new(flow_source(), resource_id: "flow", revision: 1)

    assert {:ok, invocation} =
             CallInvocation.new(%{flow: %{id: "flow", revision: 1}, transport: %{type: "web"}},
               tenant_id: "t",
               actor_id: "a"
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})
    agent = plan.participants["agent"]

    capabilities = %{
      agent.capabilities
      | speech_to_speech: flow.default_capabilities.speech_to_speech
    }

    forged = %{
      plan
      | participants: Map.put(plan.participants, "agent", %{agent | capabilities: capabilities})
    }

    assert {:error,
            %{details: %{"path" => ["participants", "agent", "capabilities", "speech_to_speech"]}}} =
             Vxpipe.CallEngine.PlanStartup.validate(forged, [])
  end

  test "only transfer-admitted humans consume a briefing credential and compiled voice" do
    direct = %{
      type: "human",
      connection: %{service: "web", mode: "receive", admission: "start_call"}
    }

    transfer = put_in(direct.connection.admission, "transfer")

    voice = %{
      provider: "deepgram",
      model: "flux-haley-en",
      credential_name: "briefing",
      options: %{encoding: "linear16", sample_rate: 24_000}
    }

    entry = %{
      type: "entry",
      wait_for_key_ms: 1000,
      keypad_actions: %{caller: %{"1" => %{type: "transfer", participant: "staff"}}}
    }

    source = %{
      schema_version: FlowDefinition.schema_version(),
      defaults: %{model_type: "llm", capabilities: %{}},
      incoming_call: %{caller: "caller", handled_by: "receiver"},
      participants: %{
        "caller" => direct,
        "receiver" => direct,
        "staff" => transfer,
        "__entry__" => entry
      }
    }

    for {input, path} <- [
          {put_in(source, [:defaults, :capabilities, :text_to_speech], voice),
           ["defaults", "capabilities", "text_to_speech"]},
          {put_in(source, [:participants, "staff", :capabilities], %{text_to_speech: voice}),
           ["participants", "staff", "capabilities", "text_to_speech"]}
        ] do
      assert {:ok, flow} = FlowDefinition.new(input, resource_id: "flow", revision: 1)

      assert [[%{owner: "staff", purpose: :staff_briefing, status: :required, path: ^path}]] =
               CapabilityRequirements.credential_groups(flow)

      assert {:ok, invocation} =
               CallInvocation.new(%{flow: %{id: "flow", revision: 1}, transport: %{type: "web"}},
                 tenant_id: "t",
                 actor_id: "a"
               )

      assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})
      assert plan.participants["staff"].capabilities.text_to_speech.credential_name == "briefing"

      for key <- ["caller", "receiver", "__entry__"],
          do: assert(is_nil(plan.participants[key].capabilities.text_to_speech))
    end

    outgoing =
      source
      |> Map.delete(:incoming_call)
      |> Map.put(:outgoing_call, %{callee: "caller", handled_by: "receiver"})
      |> put_in([:participants, "receiver"], %{
        type: "agent",
        prompt: "Help.",
        model_type: "speech_to_speech",
        capabilities: %{speech_to_speech: %{provider: "morse", model: "morse-duplex"}}
      })
      |> put_in([:participants, "caller", :connection], %{
        service: "phone",
        mode: "dial",
        number: "+15550001000"
      })
      |> put_in([:defaults, :capabilities, :text_to_speech], voice)

    assert {:ok, flow} = FlowDefinition.new(outgoing, resource_id: "flow", revision: 1)

    assert [[%{owner: "staff", purpose: :staff_briefing}]] =
             CapabilityRequirements.credential_groups(flow)
  end

  test "a supplied plan requires a private briefing voice for staff" do
    source =
      put_in(flow_source(), [:participants, "staff"], %{
        type: "human",
        connection: %{service: "web", mode: "receive", admission: "transfer"}
      })

    assert {:ok, flow} = FlowDefinition.new(source, resource_id: "flow", revision: 1)

    assert {:ok, invocation} =
             CallInvocation.new(%{flow: %{id: "flow", revision: 1}, transport: %{type: "web"}},
               tenant_id: "t",
               actor_id: "a"
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})
    staff = plan.participants["staff"]
    incomplete = %{staff | capabilities: %{staff.capabilities | text_to_speech: nil}}
    plan = %{plan | participants: Map.put(plan.participants, "staff", incomplete)}

    assert {:error,
            %{details: %{"path" => ["participants", "staff", "capabilities", "text_to_speech"]}}} =
             Vxpipe.CallEngine.PlanStartup.validate(plan, [])
  end

  defp flow_source do
    %{
      schema_version: FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "agent"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{provider: "morse", model: "morse"},
          text_to_speech: %{provider: "morse", model: "morse"},
          model_inference: %{provider: "fixture", model: "test"},
          speech_to_speech: %{provider: "morse", model: "morse"}
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "agent" => %{type: "agent", prompt: "Help."}
      }
    }
  end

  test "caller STT is required for LLM agents at the call default path" do
    source =
      update_in(flow_source(), [:defaults, :capabilities], &Map.delete(&1, :speech_to_text))

    assert {:ok, flow} = FlowDefinition.new(source, resource_id: "flow", revision: 1)
    uses = CapabilityRequirements.consumers(flow)

    assert Enum.any?(
             uses,
             &match?(
               %{
                 owner: "caller",
                 purpose: :caller_recognition,
                 kind: :speech_to_text,
                 status: :required,
                 selection: nil,
                 path: ["defaults", "capabilities", "speech_to_text"]
               },
               &1
             )
           )

    assert [%{details: %{"path" => ["defaults", "capabilities", "speech_to_text"]}} = error] =
             CapabilityRequirements.missing_models(flow)

    assert error.details["consumer"] == "caller"
    assert error.details["purpose"] == "caller_recognition"

    assert {:ok, invocation} =
             CallInvocation.new(%{flow: %{id: "flow", revision: 1}, transport: %{type: "web"}},
               tenant_id: "tenant",
               actor_id: "actor"
             )

    assert {:error, %{details: %{"path" => ["defaults", "capabilities", "speech_to_text"]}}} =
             FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})
  end

  test "caller STT requirement follows effective STS turn control" do
    base =
      flow_source()
      |> put_in([:defaults, :model_type], "speech_to_speech")
      |> update_in([:defaults, :capabilities], &Map.delete(&1, :speech_to_text))

    for {turn_control, required?} <- [{"provider", false}, {"external", true}, {"hybrid", true}] do
      source =
        put_in(base, [:defaults, :capabilities, :speech_to_speech], %{
          provider: "morse",
          model: "morse",
          options: %{turn_control: turn_control}
        })

      assert {:ok, flow} = FlowDefinition.new(source, resource_id: "flow", revision: 1)

      missing = CapabilityRequirements.missing_models(flow)

      if required? do
        assert [%{details: %{"path" => ["defaults", "capabilities", "speech_to_text"]}}] =
                 missing,
               "expected caller STT requirement for #{turn_control}"

        assert hd(missing).details["purpose"] == "caller_recognition"
      else
        assert missing == [], "expected no caller STT requirement for #{turn_control}"
      end
    end
  end

  test "optional configured caller STT is compiled and staff override works without call STT" do
    provider_source =
      flow_source()
      |> put_in([:defaults, :model_type], "speech_to_speech")
      |> put_in([:defaults, :capabilities, :speech_to_speech], %{
        provider: "morse",
        model: "morse",
        options: %{turn_control: "provider"}
      })

    assert {:ok, flow} = FlowDefinition.new(provider_source, resource_id: "flow", revision: 1)
    assert CapabilityRequirements.missing_models(flow) == []

    assert {:ok, invocation} =
             CallInvocation.new(%{flow: %{id: "flow", revision: 1}, transport: %{type: "web"}},
               tenant_id: "tenant",
               actor_id: "actor"
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})
    assert plan.participants["caller"].capabilities.speech_to_text.provider == "morse"

    staff_source =
      provider_source
      |> update_in([:defaults, :capabilities], &Map.delete(&1, :speech_to_text))
      |> put_in([:participants, "staff"], %{
        type: "human",
        connection: %{service: "web", mode: "receive", admission: "transfer"},
        capabilities: %{speech_to_text: %{provider: "morse", model: "morse"}}
      })

    assert {:ok, staff_flow} = FlowDefinition.new(staff_source, resource_id: "flow", revision: 1)
    assert CapabilityRequirements.missing_models(staff_flow) == []

    assert {:ok, staff_plan} =
             FlowDefinitionCompiler.compile(staff_flow, invocation, %{host_tools: %{}})

    assert is_nil(staff_plan.participants["caller"].capabilities.speech_to_text)
    assert staff_plan.participants["staff"].capabilities.speech_to_text.provider == "morse"
  end
end
