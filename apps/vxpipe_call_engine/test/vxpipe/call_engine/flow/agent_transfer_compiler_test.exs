defmodule Vxpipe.CallEngine.Flow.AgentTransferCompilerTest do
  use ExUnit.Case, async: true

  alias Vxpipe.AgentRuntime.ToolDescriptor
  alias Vxpipe.AgentRuntime.ToolRegistry
  alias Vxpipe.CallEngine.AgentRuntime.ToolDescriptors
  alias Vxpipe.CallEngine.FlowDefinition
  alias Vxpipe.CallEngine.CallInvocation
  alias Vxpipe.CallEngine.FlowDefinitionCompiler
  alias Vxpipe.CallEngine.Error
  alias Vxpipe.CallEngine.PlanStartup
  alias Vxpipe.CallEngine.ResolvedCallPlan.ToolBinding
  alias Vxpipe.CallEngine.TestAgentRuntimeModelProvider
  alias Vxpipe.CallEngine.Tool.InvocationBinding
  alias Vxpipe.CallEngine.Tool.ParticipantTransfer.Binding

  test "carries validated keypad actions and the selected DTMF source into the plan" do
    for extra <- [%{}, %{dtmf: %{source: "media_stream"}}] do
      input =
        transfer_flow()
        |> Map.merge(extra)
        |> put_in([:participants, "reception", :keypad_actions], %{
          "caller" => %{"9" => %{type: "transfer", participant: "billing"}}
        })

      assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 7)
      assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation(), registries())
      assert plan.dtmf_source == :media_stream

      assert [
               %{
                 __struct__: _,
                 type: :transfer,
                 key: "9",
                 pressed_by: :caller,
                 participant: "billing"
               }
             ] = plan.participants["reception"].keypad_actions

      assert plan.participants["billing"].keypad_actions == []
    end
  end

  test "orders keypad actions by digit then presser and resolves self to the owner" do
    transfer = %{"type" => "transfer", "participant" => "billing"}
    keys = ~w(1 2 3 4 5 6 7 8 9 0 * #)
    group = Map.new(keys, &{&1, transfer})
    actions = %{"self" => group, "caller" => group}

    input = put_in(transfer_flow(), [:participants, "caller", :keypad_actions], actions)
    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 7)
    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation(), registries())

    assert Enum.map(plan.participants["caller"].keypad_actions, &{&1.key, &1.pressed_by}) ==
             for(key <- keys, presser <- [:caller, "caller"], do: {key, presser})
  end

  @tag :tmp_dir
  test "a fresh VM safely decodes keypad actions and compiled private briefings", %{tmp_dir: dir} do
    input =
      transfer_flow()
      |> put_in([:participants, "staff"], %{
        type: "human",
        connection: %{service: "web", mode: "receive", admission: "transfer"}
      })
      |> put_in(
        [:participants, "staff", :transfer_notice],
        "{% for n in (1..2) %}{% assign label = ticket.flag | default: 'hold' %}{% capture line %}{{ n }} {{ label }}{% endcapture %}{{ line }}{% endfor %}"
      )
      |> put_in([:participants, "caller", :keypad_actions], %{
        "caller" => %{"9" => %{type: "transfer", participant: "billing"}}
      })
      |> Map.put(:call_variables, %{
        sections: %{
          "ticket" => %{
            schema: %{"type" => "object", "properties" => %{"flag" => %{"type" => "boolean"}}}
          }
        }
      })

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 7)
    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation(), registries())
    assert plan.participants["staff"].briefing_template
    path = Path.join(dir, "plan.etf")
    File.write!(path, :erlang.term_to_binary(plan))
    paths = Enum.flat_map(:code.get_path(), &["-pa", List.to_string(&1)])

    script = """
    Vxpipe.CallEngine.ResolvedCallPlan.ensure_data_loaded!()
    File.read!(hd(System.argv())) |> :erlang.binary_to_term([:safe])
    """

    assert {_, 0} =
             System.cmd("elixir", ["--erl", "+S 2:2"] ++ paths ++ ["-e", script, "--", path],
               stderr_to_stdout: true
             )
  end

  test "derives one default-blocking transfer tool from an agent allowlist" do
    assert {:ok, flow} =
             transfer_flow()
             |> FlowDefinition.new(resource_id: "support", revision: 7)

    assert flow.participants["reception"].transfers == ["billing"]

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(flow, invocation(), registries())

    reception = plan.participants["reception"]
    billing = plan.participants["billing"]

    assert %ToolBinding{
             name: "transfer",
             type: :participant_transfer,
             conversation_mode: :blocking,
             transfer: %Binding{} = binding
           } = reception.tools["transfer"]

    assert binding.source_flow_key == "reception"
    assert binding.source_participant_id == reception.participant_id
    assert binding.source_activation_id == reception.activation_id

    assert %{
             "billing" => %{
               flow_key: "billing",
               participant_id: billing.participant_id,
               description: "A billing specialist",
               reason_required: false
             }
           } == binding.targets

    assert {:ok, descriptors} = ToolDescriptors.compile(reception.tools)
    assert [%ToolDescriptor{} = descriptor] = descriptors
    assert descriptor.name == "transfer"
    assert descriptor.description == "Transfer the caller to one permitted participant."

    assert descriptor.input_schema == %{
             "type" => "object",
             "properties" => %{
               "destination" => %{
                 "type" => "string",
                 "enum" => ["billing"],
                 "description" => "Permitted destination: billing (A billing specialist)."
               }
             },
             "required" => ["destination"],
             "additionalProperties" => false
           }

    assert %InvocationBinding{
             name: "transfer",
             conversation_mode: :blocking,
             handler: {:participant_transfer, ^binding}
           } = descriptor.binding

    assert {:ok, registry} = ToolRegistry.new(descriptors)

    assert {:ok, ^descriptor} =
             ToolRegistry.resolve(registry, "transfer", %{"destination" => "billing"})

    assert {:error, :invalid_arguments} =
             ToolRegistry.resolve(registry, "transfer", %{"destination" => "caller"})

    refute inspect(descriptor) =~ reception.participant_id
    refute inspect(descriptor) =~ billing.participant_id
  end

  test "named destinations expose the name and dispatch key together" do
    input =
      transfer_flow()
      |> Map.drop([:entry_caller, :entry_receiver])
      |> Map.merge(%{
        schema_version: "20261128.01",
        incoming_call: %{caller: "caller", handled_by: "reception"}
      })
      |> put_in([:participants, "billing", :name], "Accounts team")

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 7)
    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation(), registries())
    assert {:ok, [descriptor]} = ToolDescriptors.compile(plan.participants["reception"].tools)
    destination = descriptor.input_schema["properties"]["destination"]
    assert destination["enum"] == ["billing"]
    assert destination["description"] =~ "billing (Accounts team"
    assert destination["description"] =~ "A billing specialist"
  end

  test "labels identify short destinations with no descriptions and preserve human briefing requirements" do
    source =
      transfer_flow()
      |> Map.drop([:entry_caller, :entry_receiver])
      |> Map.merge(%{
        schema_version: "20261128.01",
        incoming_call: %{caller: "caller", handled_by: "reception"}
      })
      |> put_in([:participants, "p5"], %{
        type: "agent",
        prompt: "Handle billing.",
        name: "Billing team"
      })
      |> put_in([:participants, "p6"], %{
        type: "human",
        name: "Billing desk",
        connection: %{service: "web", mode: "receive", admission: "transfer"}
      })
      |> put_in([:participants, "reception", :transfers], ["p5", "p6"])

    assert {:ok, flow} = FlowDefinition.new(source, resource_id: "support", revision: 7)
    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation(), registries())
    assert {:ok, [descriptor]} = ToolDescriptors.compile(plan.participants["reception"].tools)
    properties = descriptor.input_schema["properties"]
    assert properties["destination"]["enum"] == ["p5", "p6"]
    assert properties["destination"]["description"] =~ "p5 (Billing team)"
    assert properties["destination"]["description"] =~ "p6 (Billing desk)"
    assert properties["reason"]["description"] =~ "p6"
    assert {:ok, registry} = ToolRegistry.new([descriptor])

    assert {:ok, ^descriptor} =
             ToolRegistry.resolve(registry, "transfer", %{
               "destination" => "p6",
               "reason" => "A dispute"
             })

    assert {:participant_transfer, binding} = descriptor.binding.handler
    assert binding.targets["p6"].participant_id == plan.participants["p6"].participant_id
  end

  test "one agent can choose speech-to-speech while its peer follows call settings" do
    input =
      transfer_flow()
      |> put_in([:participants, "billing", :model_type], "speech_to_speech")
      |> put_in([:participants, "billing", :capabilities], %{
        speech_to_speech: %{provider: "morse", model: "morse"}
      })

    assert {:ok, spec} = FlowDefinition.new(input, resource_id: "support", revision: 7)
    assert {:ok, plan} = FlowDefinitionCompiler.compile(spec, invocation(), registries())
    assert plan.participants["billing"].capabilities.speech_to_speech.provider == "morse"
    assert plan.participants["billing"].capabilities.model_inference == nil
    assert plan.participants["reception"].capabilities.model_inference.provider == "fixture"
  end

  test "a speech-to-speech call default applies only to agents following that path" do
    source = transfer_flow()
    voice = %{provider: "morse", model: "morse"}

    input =
      source
      |> put_in([:defaults, :model_type], "speech_to_speech")
      |> put_in([:defaults, :capabilities], %{
        speech_to_speech: voice,
        speech_to_text: source.defaults.capabilities.speech_to_text
      })
      |> put_in([:participants, "billing", :model_type], "llm")
      |> put_in([:participants, "billing", :capabilities], source.defaults.capabilities)

    assert {:ok, spec} = FlowDefinition.new(input, resource_id: "support", revision: 7)
    assert {:ok, plan} = FlowDefinitionCompiler.compile(spec, invocation(), registries())
    assert plan.participants["reception"].capabilities.speech_to_speech.provider == "morse"
    assert plan.participants["billing"].capabilities.speech_to_speech == nil
    assert plan.participants["billing"].capabilities.model_inference.provider == "fixture"
  end

  test "an empty transfer list exposes no generated tool" do
    input = put_in(transfer_flow(), [:participants, "reception", :transfers], [])

    assert {:ok, flow} =
             FlowDefinition.new(input, resource_id: "support", revision: 7)

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(flow, invocation(), registries())

    assert plan.participants["reception"].tools == %{}
    assert {:ok, []} = ToolDescriptors.compile(plan.participants["reception"].tools)
  end

  test "rejects an authored tool that collides with the generated transfer alias" do
    input =
      put_in(
        transfer_flow(),
        [:participants, "reception", :tools],
        %{"transfer" => %{type: "platform", tool: "hangup"}}
      )

    assert {:error,
            %Error{
              code: :invalid_flow,
              details: %{"path" => ["participants", "reception", "tools", "transfer"]}
            }} = FlowDefinition.new(input, resource_id: "support", revision: 7)
  end

  test "pins a call-level total transfer attempt timeout" do
    assert {:ok, default_flow} =
             transfer_flow()
             |> FlowDefinition.new(resource_id: "support", revision: 7)

    assert default_flow.transfer_policy.attempt_timeout_ms == 30_000

    input = Map.put(transfer_flow(), :transfer_policy, %{attempt_timeout_ms: 12_000})

    assert {:ok, flow} =
             FlowDefinition.new(input, resource_id: "support", revision: 7)

    assert flow.transfer_policy.attempt_timeout_ms == 12_000

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(flow, invocation(), registries())

    assert plan.transfer_policy.attempt_timeout_ms == 12_000

    for invalid <- [0, 999, 120_001, "30000"] do
      input = Map.put(transfer_flow(), :transfer_policy, %{attempt_timeout_ms: invalid})

      assert {:error,
              %Error{
                code: :invalid_flow,
                details: %{
                  "path" => ["transfer_policy", "attempt_timeout_ms"]
                }
              }} = FlowDefinition.new(input, resource_id: "support", revision: 7)
    end
  end

  test "pins an authorized human phone participant as the inbound recovery destination" do
    input = recovery_spec()
    assert {:ok, spec} = FlowDefinition.new(input, resource_id: "support", revision: 7)
    assert spec.transfer_policy.recovery_destination == "billing"

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(spec, invocation("telephony"), registries())

    assert plan.transfer_policy.recovery_destination == "billing"
    assert plan.participants["billing"].connection.number == "+15550001002"

    for invalid <- [
          put_in(input, [:participants, "reception", :transfers], []),
          put_in(input, [:participants, "billing", :connection, :service], "other-phone"),
          put_in(input, [:participants, "billing", :connection, :number], "+15550001000"),
          put_in(input, [:transfer_policy, :recovery_destination], "reception"),
          put_in(input, [:transfer_policy, :recovery_destination], "missing")
        ] do
      assert {:error, %Error{details: %{"path" => ["transfer_policy", "recovery_destination"]}}} =
               FlowDefinition.new(invalid, resource_id: "support", revision: 8)
    end
  end

  defp recovery_spec do
    transfer_flow()
    |> put_in([:participants, "caller", :connection], %{
      service: "primary-phone",
      mode: "receive",
      admission: "start_call",
      number: "+15550001000"
    })
    |> put_in([:participants, "billing"], %{
      type: "human",
      description: "A billing specialist",
      connection: %{service: "primary-phone", mode: "dial", number: "+15550001002"}
    })
    |> Map.put(:transfer_policy, %{recovery_destination: "billing"})
  end

  test "accepts historical history settings and compiles fresh agent destinations" do
    assert {:ok, default_flow} =
             transfer_flow()
             |> FlowDefinition.new(resource_id: "support", revision: 7)

    assert default_flow.participants["billing"].transfer_history.mode == :fresh
    assert default_flow.participants["billing"].transfer_history.turns == nil

    cases = [
      {%{mode: "fresh"}, %{mode: :fresh, turns: nil}},
      {%{mode: "all_spoken"}, %{mode: :all_spoken, turns: nil}},
      {%{mode: "last_n_spoken", turns: 6}, %{mode: :last_n_spoken, turns: 6}},
      {%{mode: "selected"}, %{mode: :selected, turns: nil}}
    ]

    for {authored, expected} <- cases do
      input =
        put_in(transfer_flow(), [:participants, "billing", :transfer_history], authored)

      assert {:ok, flow} =
               FlowDefinition.new(input, resource_id: "support", revision: 7)

      assert Map.take(flow.participants["billing"].transfer_history, [:mode, :turns]) ==
               expected

      assert {:ok, plan} =
               FlowDefinitionCompiler.compile(flow, invocation(), registries())

      assert %{mode: :fresh, turns: nil} = plan.participants["billing"].transfer_history
    end
  end

  test "a legacy selected agent destination requires only its destination name" do
    input =
      put_in(
        transfer_flow(),
        [:participants, "billing", :transfer_history],
        %{mode: "selected"}
      )

    assert {:ok, flow} =
             FlowDefinition.new(input, resource_id: "support", revision: 7)

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(flow, invocation(), registries())

    reception = plan.participants["reception"]
    assert {:ok, [descriptor]} = ToolDescriptors.compile(reception.tools)

    assert descriptor.input_schema == %{
             "type" => "object",
             "properties" => %{
               "destination" => %{
                 "type" => "string",
                 "enum" => ["billing"],
                 "description" => "Permitted destination: billing (A billing specialist)."
               }
             },
             "required" => ["destination"],
             "additionalProperties" => false
           }

    assert {:ok, registry} = ToolRegistry.new([descriptor])

    assert {:error, :invalid_arguments} =
             ToolRegistry.resolve(registry, "transfer", %{
               "destination" => "billing",
               "reason" => "The caller needs help understanding invoice 17."
             })

    assert {:ok, ^descriptor} =
             ToolRegistry.resolve(registry, "transfer", %{"destination" => "billing"})
  end

  test "pins a web human transfer destination and requires a private briefing reason" do
    input =
      transfer_flow()
      |> put_in([:participants, "reception", :transfers], ["human-support"])
      |> put_in(
        [:participants, "human-support"],
        %{
          type: "human",
          description: "A human support specialist",
          connection: %{service: "web", mode: "receive", admission: "transfer"},
          transfer_notice: "This call is recorded."
        }
      )

    assert {:ok, flow} =
             FlowDefinition.new(input, resource_id: "support", revision: 7)

    assert flow.participants["human-support"].connection.admission == :transfer
    assert flow.participants["human-support"].transfer_notice == "This call is recorded."

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(flow, invocation(), registries())

    reception = plan.participants["reception"]
    support = plan.participants["human-support"]
    assert support.connection.admission == :transfer
    assert support.transfer_notice == "This call is recorded."

    assert %{reason_required: true, participant_id: support_participant_id} =
             reception.tools["transfer"].transfer.targets["human-support"]

    assert support_participant_id == support.participant_id

    assert {:ok, [descriptor]} = ToolDescriptors.compile(reception.tools)
    assert {:ok, registry} = ToolRegistry.new([descriptor])

    assert {:error, :invalid_arguments} =
             ToolRegistry.resolve(registry, "transfer", %{"destination" => "human-support"})

    assert {:ok, ^descriptor} =
             ToolRegistry.resolve(registry, "transfer", %{
               "destination" => "human-support",
               "reason" => "Taylor is calling about order 17."
             })
  end

  test "projects mixed transfer argument requirements without provider combinators" do
    input =
      transfer_flow()
      |> put_in(
        [:participants, "reception", :transfers],
        ["billing", "human-support"]
      )
      |> put_in(
        [:participants, "human-support"],
        %{
          type: "human",
          description: "A human support specialist",
          connection: %{service: "web", mode: "receive", admission: "transfer"},
          transfer_notice: "This call is recorded."
        }
      )

    assert {:ok, flow} =
             FlowDefinition.new(input, resource_id: "support", revision: 7)

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(flow, invocation(), registries())

    assert {:ok, [descriptor]} =
             plan.participants["reception"].tools
             |> ToolDescriptors.compile()

    assert descriptor.input_schema == %{
             "type" => "object",
             "properties" => %{
               "destination" => %{
                 "type" => "string",
                 "enum" => ["billing", "human-support"],
                 "description" =>
                   "Permitted destinations: billing (A billing specialist), human-support (A human support specialist)."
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
  end

  test "rejects a human transfer target whose connection is an entry admission" do
    input =
      transfer_flow()
      |> put_in([:participants, "reception", :transfers], ["human-support"])
      |> put_in(
        [:participants, "human-support"],
        %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        }
      )

    assert {:error,
            %Error{
              code: :invalid_flow,
              details: %{
                "path" => ["participants", "reception", "transfers", "0"]
              }
            }} = FlowDefinition.new(input, resource_id: "support", revision: 7)
  end

  test "rejects malformed destination transfer history policies at their exact path" do
    cases = [
      {%{mode: "last_n_spoken"}, ["participants", "billing", "transfer_history", "turns"]},
      {%{mode: "last_n_spoken", turns: 0},
       ["participants", "billing", "transfer_history", "turns"]},
      {%{mode: "fresh", turns: 4}, ["participants", "billing", "transfer_history", "turns"]},
      {%{mode: "everything"}, ["participants", "billing", "transfer_history", "mode"]}
    ]

    for {authored, path} <- cases do
      input =
        put_in(transfer_flow(), [:participants, "billing", :transfer_history], authored)

      assert {:error,
              %Error{
                code: :invalid_flow,
                details: %{"path" => ^path}
              }} = FlowDefinition.new(input, resource_id: "support", revision: 7)
    end
  end

  test "the supervised invocation timeout encloses the total transfer budget" do
    input =
      transfer_flow()
      |> put_in([:defaults, :capabilities], %{
        speech_to_text: %{provider: "morse", model: "morse"},
        model_inference: %{provider: "fixture", model: "default"},
        text_to_speech: %{provider: "morse", model: "morse"}
      })
      |> Map.put(:transfer_policy, %{attempt_timeout_ms: 120_000})

    assert {:ok, flow} =
             FlowDefinition.new(input, resource_id: "support", revision: 7)

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation(), registries())

    settings = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    agent_runtime =
      settings
      |> Keyword.fetch!(:agent_runtime)
      |> Keyword.put(:fixture, {TestAgentRuntimeModelProvider, [owner: self()]})
      |> Keyword.put(:tool_invocation_timeout_ms, 30_000)

    assert {:ok, startup} =
             PlanStartup.new(plan,
               owner: self(),
               agent_runtime: agent_runtime,
               agent_request_options: [],
               speech_to_text: [providers: %{}],
               text_to_speech: [providers: %{}]
             )

    assert startup.agent_activation[:tool_invocation_timeout_ms] == 121_000
  end

  test "a generated transfer tool accepts the ordinary participant-local visibility override" do
    input =
      Map.put(transfer_flow(), :tool_visibility_overrides, %{
        "reception" => %{"transfer" => "metadata"}
      })

    assert {:ok, flow} =
             FlowDefinition.new(input, resource_id: "support", revision: 7)

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(flow, invocation(), registries())

    reception = plan.participants["reception"]
    assert plan.tool_visibility.overrides[reception.participant_id] == %{"transfer" => :metadata}
  end

  test "rejects malformed, duplicate, missing, self, and non-agent destinations" do
    cases = [
      {[12], ["participants", "reception", "transfers", "0"]},
      {["billing", "billing"], ["participants", "reception", "transfers", "1"]},
      {["missing"], ["participants", "reception", "transfers", "0"]},
      {["reception"], ["participants", "reception", "transfers", "0"]},
      {["caller"], ["participants", "reception", "transfers", "0"]}
    ]

    for {transfers, path} <- cases do
      input = put_in(transfer_flow(), [:participants, "reception", :transfers], transfers)

      assert {:error,
              %Error{
                code: :invalid_flow,
                message: "The flow is invalid.",
                details: %{"path" => ^path}
              }} = FlowDefinition.new(input, resource_id: "support", revision: 7)
    end
  end

  defp transfer_flow do
    %{
      schema_version: FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "reception"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{provider: "morse", model: "morse"},
          model_inference: %{provider: "fixture", model: "default"},
          text_to_speech: %{provider: "morse", model: "morse"}
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "reception" => %{
          type: "agent",
          prompt: "Route the caller safely.",
          tools: %{},
          transfers: ["billing"]
        },
        "billing" => %{
          type: "agent",
          description: "A billing specialist",
          prompt: "Help with billing.",
          tools: %{},
          transfers: []
        }
      }
    }
  end

  defp invocation(transport \\ "web") do
    {:ok, invocation} =
      CallInvocation.new(
        %{
          flow: %{id: "support", revision: 7},
          initial_variables: %{},
          transport: %{type: transport}
        },
        tenant_id: "tenant-demo",
        actor_id: "actor-demo"
      )

    invocation
  end

  defp registries do
    %{
      host_tools: %{}
    }
  end
end
