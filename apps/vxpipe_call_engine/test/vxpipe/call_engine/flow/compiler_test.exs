defmodule Vxpipe.CallEngine.Flow.CompilerTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.FlowDefinition

  alias Vxpipe.CallEngine.Flow.{
    CapabilitySelection,
    ConnectionIntent,
    Participant,
    ToolSelection,
    ToolVisibility
  }

  alias Vxpipe.CallEngine.CallInvocation
  alias Vxpipe.CallEngine.FlowDefinitionCompiler
  alias Vxpipe.CallEngine.Error
  alias Vxpipe.CallEngine.ResolvedCallPlan
  alias Vxpipe.CallEngine.ResolvedCallPlan.ToolVisibility, as: ResolvedToolVisibility
  alias Vxpipe.CallEngine.ResolvedCallPlan.ToolBinding
  alias Vxpipe.CallEngine.Tool.CurrentTime

  @schema_version FlowDefinition.schema_version()

  test "Elixir and JSON inputs produce the same typed flow" do
    input = flow_input()

    assert {:ok, from_elixir} =
             FlowDefinition.new(input, resource_id: "support", revision: 7)

    assert {:ok, from_json} =
             input
             |> JSON.encode!()
             |> FlowDefinition.from_json(resource_id: "support", revision: 7)

    assert from_elixir == from_json
    assert from_elixir.schema_version == @schema_version
    assert from_elixir.resource_id == "support"
    assert from_elixir.revision == 7
    assert from_elixir.entry_caller == "caller"
    assert from_elixir.entry_receiver == "reception"
    assert from_elixir.tool_visibility == %ToolVisibility{default: :hidden, overrides: %{}}

    assert %Participant{
             kind: :human,
             connection: %ConnectionIntent{
               service: :web,
               mode: :receive,
               admission: :start_call
             }
           } = from_elixir.participants["caller"]

    assert %Participant{
             kind: :agent,
             prompt: "Answer clearly.",
             first_message: :wait_for_input,
             transfers: []
           } = from_elixir.participants["reception"]
  end

  test "rejects invalid entry references with paths before compilation" do
    cases = [
      {update_in(flow_input(), [:incoming_call], &Map.delete(&1, :caller)),
       ["incoming_call", "caller"]},
      {put_in(flow_input(), [:incoming_call, :caller], 12), ["incoming_call", "caller"]},
      {put_in(flow_input(), [:incoming_call, :caller], "missing"), ["incoming_call", "caller"]},
      {put_in(flow_input(), [:incoming_call, :handled_by], "caller"),
       ["incoming_call", "handled_by"]}
    ]

    for {input, path} <- cases do
      assert {:error,
              %Error{
                code: :invalid_flow,
                message: "The flow is invalid.",
                details: %{"path" => ^path}
              }} = FlowDefinition.new(input, resource_id: "support", revision: 7)
    end
  end

  test "accepts a human entry receiver without inventing an agent activation" do
    input =
      put_in(flow_input(), [:participants, "reception"], %{
        type: "human",
        description: "The receiving person",
        connection: %{
          service: "web",
          mode: "receive",
          admission: "start_call"
        }
      })

    assert {:ok, flow} =
             FlowDefinition.new(input, resource_id: "human-support", revision: 1)

    assert flow.participants["reception"].kind == :human

    assert {:ok, invocation} =
             CallInvocation.new(invocation_input(),
               tenant_id: "tenant-demo",
               actor_id: "actor-demo"
             )

    invocation = %{
      invocation
      | flow_id: "human-support",
        flow_revision: 1
    }

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, registries())
    assert plan.participants["reception"].kind == :human
    assert plan.participants["reception"].activation_id == nil
  end

  test "rejects previously accepted flow schemas at the version field" do
    for version <- ["20260915.01", "20261004.01", "20261125.01"] do
      assert {:error, %Error{code: :invalid_flow, details: %{"path" => ["schema_version"]}}} =
               FlowDefinition.new(%{flow_input() | schema_version: version},
                 resource_id: "support",
                 revision: 1
               )
    end
  end

  test "requires an explicit call model type and retains it independently of model selections" do
    for {value, type} <- [{"llm", :llm}, {"speech_to_speech", :speech_to_speech}] do
      source = put_in(flow_input(), [:defaults, :model_type], value)
      assert {:ok, flow} = FlowDefinition.new(source, resource_id: "support", revision: 1)
      assert flow.default_model_type == type
    end

    for defaults <- [%{}, %{model_type: "unknown"}, %{model_type: nil}] do
      source = Map.put(flow_input(), :defaults, defaults)

      assert {:error, %Error{details: %{"path" => ["defaults", "model_type"]}}} =
               FlowDefinition.new(source, resource_id: "support", revision: 1)
    end
  end

  test "rejects unsupported schema versions, fields, and participant options" do
    cases = [
      {%{flow_input() | schema_version: "20260906.02"}, ["schema_version"]},
      {Map.put(flow_input(), :provider_api_key, "do-not-echo-me"), ["provider_api_key"]},
      {put_in(flow_input(), [:participants, "caller", :prompt], "wrong kind"),
       ["participants", "caller", "prompt"]},
      {put_in(
         flow_input(),
         [:participants, "caller", :connection, :service],
         "bad service"
       ), ["participants", "caller", "connection", "service"]},
      {put_in(
         flow_input(),
         [:participants, "reception", :tools, "get_current_time", :type],
         "mcp"
       ), ["participants", "reception", "tools", "get_current_time", "integration"]},
      {put_in(
         flow_input(),
         [:participants, "reception", :tools, "get_current_time", :conversation_mode],
         "inline"
       ), ["participants", "reception", "tools", "get_current_time", "conversation_mode"]},
      {put_in(
         flow_input(),
         [:participants, "reception", :tools],
         %{"transfer" => %{type: "host", tool: "get_current_time"}}
       ), ["participants", "reception", "tools", "transfer"]},
      {put_in(flow_input(), [:participants, "reception", :transfers], ["caller"]),
       ["participants", "reception", "transfers", "0"]}
    ]

    for {input, path} <- cases do
      assert {:error, %Error{code: :invalid_flow, details: details}} =
               FlowDefinition.new(input, resource_id: "support", revision: 7)

      assert details["path"] == path
      refute inspect(details) =~ "do-not-echo-me"
    end
  end

  test "parses a remote MCP operation under its model-visible local alias" do
    input =
      put_in(
        flow_input(),
        [:participants, "reception", :tools],
        %{
          "customer_lookup" => %{
            type: "mcp",
            integration: "records",
            tool: "lookup_customer"
          }
        }
      )

    assert {:ok, flow} =
             FlowDefinition.new(input, resource_id: "support", revision: 7)

    assert %ToolSelection{
             name: "customer_lookup",
             type: :mcp,
             integration: "records",
             tool: "lookup_customer"
           } = flow.participants["reception"].tools["customer_lookup"]

    assert {:ok, invocation} =
             CallInvocation.new(invocation_input(),
               tenant_id: "tenant-demo",
               actor_id: "actor-demo"
             )

    assert {:error,
            %Error{
              code: :flow_resolution_failed,
              details: %{
                "path" => ["participants", "reception", "tools", "customer_lookup"]
              }
            }} = FlowDefinitionCompiler.compile(flow, invocation, registries())
  end

  test "defaults tool conversation admission to blocking and accepts an explicit non-blocking opt-out" do
    assert {:ok, blocking_flow} =
             FlowDefinition.new(flow_input(), resource_id: "support", revision: 7)

    assert %ToolSelection{conversation_mode: :blocking} =
             blocking_flow.participants["reception"].tools["get_current_time"]

    assert {:ok, invocation} =
             CallInvocation.new(invocation_input(),
               tenant_id: "tenant-demo",
               actor_id: "actor-demo"
             )

    assert {:ok, blocking_plan} =
             FlowDefinitionCompiler.compile(blocking_flow, invocation, registries())

    assert %ToolBinding{conversation_mode: :blocking} =
             blocking_plan.participants["reception"].tools["get_current_time"]

    non_blocking_input =
      put_in(
        flow_input(),
        [:participants, "reception", :tools, "get_current_time", :conversation_mode],
        "non_blocking"
      )

    assert {:ok, non_blocking_flow} =
             FlowDefinition.new(non_blocking_input, resource_id: "support", revision: 7)

    assert %ToolSelection{conversation_mode: :non_blocking} =
             non_blocking_flow.participants["reception"].tools["get_current_time"]

    assert {:ok, non_blocking_plan} =
             FlowDefinitionCompiler.compile(non_blocking_flow, invocation, registries())

    assert %ToolBinding{conversation_mode: :non_blocking} =
             non_blocking_plan.participants["reception"].tools["get_current_time"]
  end

  test "invocation identity comes from trusted options and entry overrides are rejected" do
    input = %{
      flow: %{id: "support", revision: 7},
      transport: %{type: "web"},
      initial_variables: %{}
    }

    assert {:ok, invocation} =
             CallInvocation.new(input,
               tenant_id: "tenant-demo",
               actor_id: "actor-demo",
               call_id: "call-demo",
               room_id: "room-demo"
             )

    assert invocation.tenant_id == "tenant-demo"
    assert invocation.actor_id == "actor-demo"
    assert invocation.flow_id == "support"
    assert invocation.flow_revision == 7
    assert invocation.transport == :web

    for forbidden <- [:tenant_id, :entry_caller, :entry_receiver, :limits] do
      assert {:error,
              %Error{
                code: :invalid_call_invocation,
                message: "The call invocation is invalid.",
                details: %{"path" => [path]}
              }} =
               CallInvocation.new(Map.put(input, forbidden, "override"),
                 tenant_id: "tenant-demo",
                 actor_id: "actor-demo"
               )

      assert path == Atom.to_string(forbidden)
    end
  end

  test "accepts every URL-safe leading character used by tenant keys" do
    for tenant_id <- ["-tenant-key", "_tenant-key"] do
      assert {:ok, invocation} =
               CallInvocation.new(invocation_input(),
                 tenant_id: tenant_id,
                 actor_id: "actor-demo"
               )

      assert invocation.tenant_id == tenant_id
    end
  end

  test "compiles a pinned plan from inline capabilities and the host-tool registry" do
    assert {:ok, flow} =
             FlowDefinition.new(flow_input(), resource_id: "support", revision: 7)

    assert {:ok, invocation} =
             CallInvocation.new(invocation_input(),
               tenant_id: "tenant-demo",
               actor_id: "actor-demo",
               call_id: "call-one",
               room_id: "room-one"
             )

    registries = registries()

    assert {:ok, %ResolvedCallPlan{} = plan} =
             FlowDefinitionCompiler.compile(flow, invocation, registries)

    assert plan.flow_id == "support"
    assert plan.flow_revision == 7
    assert plan.schema_version == @schema_version
    assert plan.tenant_id == "tenant-demo"
    assert plan.call_id == "call-one"
    assert plan.room_id == "room-one"
    assert plan.entry_caller == "caller"
    assert plan.entry_receiver == "reception"
    assert plan.tool_visibility == %ResolvedToolVisibility{default: :hidden, overrides: %{}}

    caller = plan.participants["caller"]
    receiver = plan.participants["reception"]

    assert caller.flow_key == "caller"
    assert receiver.flow_key == "reception"
    assert caller.participant_id != receiver.participant_id
    assert caller.activation_id == nil
    assert String.starts_with?(receiver.activation_id, "act_")

    assert %CapabilitySelection{
             kind: :speech_to_text,
             provider: "morse",
             model: "morse",
             options: %{}
           } = caller.capabilities.speech_to_text

    assert receiver.capabilities.speech_to_text == nil

    assert %CapabilitySelection{
             kind: :model_inference,
             provider: "fixture",
             model: "careful",
             options: %{}
           } = receiver.capabilities.model_inference

    assert %ToolBinding{
             name: "get_current_time",
             action: CurrentTime,
             type: :host
           } = receiver.tools["get_current_time"]

    changed =
      put_in(
        flow_input(),
        [:participants, "reception", :capabilities, :model_inference, :model],
        "changed"
      )

    assert changed.participants["reception"].capabilities.model_inference.model == "changed"
    assert receiver.capabilities.model_inference.model == "careful"
  end

  test "resolves and pins flow, tenant, application, and platform duration precedence" do
    omitted_input = Map.delete(flow_input(), :limits)

    assert {:ok, omitted_flow} =
             FlowDefinition.new(omitted_input, resource_id: "support", revision: 7)

    assert omitted_flow.max_duration_ms == nil

    assert {:ok, invocation} =
             CallInvocation.new(invocation_input(),
               tenant_id: "tenant-demo",
               actor_id: "actor-demo",
               call_id: "call-duration",
               room_id: "room-duration"
             )

    assert {:ok, tenant_plan} =
             FlowDefinitionCompiler.compile(omitted_flow, invocation, registries(),
               duration_limits: [tenant: 90_000, application: 120_000]
             )

    assert tenant_plan.max_duration_ms == 90_000

    assert {:ok, application_plan} =
             FlowDefinitionCompiler.compile(omitted_flow, invocation, registries(),
               duration_limits: [application: 120_000]
             )

    assert application_plan.max_duration_ms == 120_000

    assert {:ok, platform_plan} =
             FlowDefinitionCompiler.compile(omitted_flow, invocation, registries())

    assert platform_plan.max_duration_ms == 1_800_000

    assert {:ok, explicit_flow} =
             FlowDefinition.new(flow_input(), resource_id: "support", revision: 7)

    assert {:ok, explicit_plan} =
             FlowDefinitionCompiler.compile(explicit_flow, invocation, registries(),
               duration_limits: [tenant: 90_000, application: 120_000]
             )

    assert explicit_plan.max_duration_ms == 1_800_000
  end

  test "validates and resolves participant-local tool visibility overrides" do
    reception = get_in(flow_input(), [:participants, "reception"])

    input =
      flow_input()
      |> Map.put(:tool_visibility, "full")
      |> Map.put(:tool_visibility_overrides, %{
        "reception" => %{"get_current_time" => "metadata"},
        "billing" => %{"get_current_time" => "hidden"}
      })
      |> put_in([:participants, "billing"], reception)

    assert {:ok, flow} =
             FlowDefinition.new(input, resource_id: "support", revision: 7)

    assert flow.tool_visibility == %ToolVisibility{
             default: :full,
             overrides: %{
               "reception" => %{"get_current_time" => :metadata},
               "billing" => %{"get_current_time" => :hidden}
             }
           }

    assert {:ok, invocation} =
             CallInvocation.new(invocation_input(),
               tenant_id: "tenant-demo",
               actor_id: "actor-demo"
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, registries())

    reception_id = plan.participants["reception"].participant_id
    billing_id = plan.participants["billing"].participant_id

    assert %ResolvedToolVisibility{default: :full, overrides: overrides} =
             plan.tool_visibility

    assert overrides == %{
             reception_id => %{"get_current_time" => :metadata},
             billing_id => %{"get_current_time" => :hidden}
           }
  end

  test "rejects invalid tool visibility policies with precise paths" do
    cases = [
      {Map.put(flow_input(), :tool_visibility, "verbose"), ["tool_visibility"]},
      {Map.put(flow_input(), :tool_visibility_overrides, []), ["tool_visibility_overrides"]},
      {Map.put(flow_input(), :tool_visibility_overrides, %{"missing" => %{}}),
       ["tool_visibility_overrides", "missing"]},
      {Map.put(flow_input(), :tool_visibility_overrides, %{"caller" => %{}}),
       ["tool_visibility_overrides", "caller"]},
      {Map.put(flow_input(), :tool_visibility_overrides, %{"reception" => []}),
       ["tool_visibility_overrides", "reception"]},
      {Map.put(flow_input(), :tool_visibility_overrides, %{
         "reception" => %{"missing" => "full"}
       }), ["tool_visibility_overrides", "reception", "missing"]},
      {Map.put(flow_input(), :tool_visibility_overrides, %{
         "reception" => %{"get_current_time" => "verbose"}
       }), ["tool_visibility_overrides", "reception", "get_current_time"]}
    ]

    for {input, path} <- cases do
      assert {:error, %Error{code: :invalid_flow, details: %{"path" => ^path}}} =
               FlowDefinition.new(input, resource_id: "support", revision: 7)
    end
  end

  test "creates fresh runtime participant and activation identities for every call" do
    assert {:ok, flow} =
             FlowDefinition.new(flow_input(), resource_id: "support", revision: 7)

    assert {:ok, first_invocation} =
             CallInvocation.new(invocation_input(),
               tenant_id: "tenant-demo",
               actor_id: "actor-demo"
             )

    assert {:ok, second_invocation} =
             CallInvocation.new(invocation_input(),
               tenant_id: "tenant-demo",
               actor_id: "actor-demo"
             )

    assert {:ok, first} = FlowDefinitionCompiler.compile(flow, first_invocation, registries())
    assert {:ok, second} = FlowDefinitionCompiler.compile(flow, second_invocation, registries())

    refute first.call_id == second.call_id
    refute first.room_id == second.room_id

    refute first.participants["caller"].participant_id ==
             second.participants["caller"].participant_id

    refute first.participants["reception"].activation_id ==
             second.participants["reception"].activation_id
  end

  test "fails safely when a tool is unavailable or aliases do not match" do
    cases = [
      {put_in(
         flow_input(),
         [:participants, "reception", :tools],
         %{"clock" => %{type: "host", tool: "get_current_time"}}
       ), registries(), ["participants", "reception", "tools", "clock"]},
      {flow_input(), put_in(registries(), [:host_tools], %{}),
       ["participants", "reception", "tools", "get_current_time"]}
    ]

    for {input, registry, path} <- cases do
      assert {:ok, flow} =
               FlowDefinition.new(input, resource_id: "support", revision: 7)

      assert {:ok, invocation} =
               CallInvocation.new(invocation_input(),
                 tenant_id: "tenant-demo",
                 actor_id: "actor-demo"
               )

      assert {:error, %Error{code: :flow_resolution_failed, details: details}} =
               FlowDefinitionCompiler.compile(flow, invocation, registry)

      assert details["path"] == path
    end
  end

  test "reports a reserved participant key at the key itself" do
    input = put_in(flow_input(), [:participants, "__room__"], %{type: "human"})

    assert {:error, %Error{details: details}} =
             FlowDefinition.new(input, resource_id: "support", revision: 1)

    assert details["path"] == ["participants", "__room__"]
    assert details["reason"] =~ "reserved"
  end

  defp flow_input do
    %{
      schema_version: @schema_version,
      name: "Customer support",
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
          description: "The caller",
          connection: %{
            service: "web",
            mode: "receive",
            admission: "start_call"
          }
        },
        "reception" => %{
          type: "agent",
          description: "The receiving agent",
          prompt: "Answer clearly.",
          first_message: %{mode: "wait_for_input"},
          capabilities: %{model_inference: %{provider: "fixture", model: "careful"}},
          tools: %{
            "get_current_time" => %{type: "host", tool: "get_current_time"}
          },
          transfers: []
        }
      },
      limits: %{max_duration_ms: 1_800_000}
    }
  end

  defp invocation_input do
    %{
      flow: %{id: "support", revision: 7},
      initial_variables: %{},
      transport: %{type: "web"}
    }
  end

  defp registries do
    %{
      host_tools: %{"get_current_time" => CurrentTime}
    }
  end
end
