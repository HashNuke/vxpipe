defmodule Vxpipe.CallEngine.Flow.RemoteMCPCompilerTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine
  alias Vxpipe.CallEngine.{FlowDefinition, CallInvocation}

  alias Vxpipe.CallEngine.RemoteMCP.{
    CatalogStore,
    Integration,
    IntegrationCatalog,
    ResolvedTool
  }

  alias Vxpipe.CallEngine.ResolvedCallPlan.ToolBinding
  alias Vxpipe.MCP.Catalog

  test "keeps the qualified registration name through compilation while preserving the remote tool name" do
    private_value = "private-authorization-sentinel"

    {:ok, integration} =
      Integration.new(
        integration_id: "records",
        configuration_generation: "config-12",
        credential_generation: "credential-7",
        catalog_generation: "catalog-4",
        catalog: catalog("lookup_customer"),
        allowed_tools: ["lookup_customer"],
        client_config: [
          endpoint: "https://records.example.test/mcp",
          authentication: [
            type: :custom_headers,
            headers: [{"authorization", private_value}]
          ]
        ],
        invocation_deadline_ms: 12_000,
        maximum_result_bytes: 65_536
      )

    {:ok, integrations} =
      IntegrationCatalog.new(
        application: %{},
        tenants: %{"tenant-demo" => %{"records" => integration}}
      )

    assert {:ok, flow} =
             FlowDefinition.new(flow_input(), resource_id: "support", revision: 7)

    assert {:ok, invocation} =
             CallInvocation.new(invocation_input(),
               tenant_id: "tenant-demo",
               actor_id: "actor-demo"
             )

    store = start_supervised!({CatalogStore, catalog: integrations})

    assert {:ok, plan} =
             CallEngine.compile_flow(
               flow,
               invocation,
               Map.delete(registries(integrations), :mcp_integrations),
               mcp_catalog_store: store
             )

    assert {:ok, snapshot_plan} =
             CallEngine.compile_flow(
               flow,
               invocation,
               Map.delete(registries(integrations), :mcp_integrations),
               mcp_catalog_store: integrations
             )

    assert snapshot_plan.participants["reception"].tools == plan.participants["reception"].tools

    assert %ToolBinding{
             name: "records__lookup_customer",
             type: :mcp,
             conversation_mode: :non_blocking,
             remote: %ResolvedTool{
               scope: {:tenant, "tenant-demo"},
               integration_id: "records",
               configuration_generation: "config-12",
               credential_generation: "credential-7",
               catalog_generation: "catalog-4",
               remote_name: "lookup_customer",
               description: "Looks up one customer.",
               input_schema: %{
                 "type" => "object",
                 "properties" => %{"customer_id" => %{"type" => "string"}},
                 "required" => ["customer_id"],
                 "additionalProperties" => false
               },
               invocation_deadline_ms: 12_000,
               maximum_result_bytes: 65_536
             }
           } = plan.participants["reception"].tools["records__lookup_customer"]

    tools = plan.participants["reception"].tools

    assert {:ok, [descriptor]} =
             Vxpipe.CallEngine.AgentRuntime.ToolDescriptors.compile(tools, nil, self())

    assert descriptor.name == "records__lookup_customer"
    assert descriptor.binding.name == descriptor.name
    assert tools[descriptor.name].remote.remote_name == "lookup_customer"

    refute inspect(plan) =~ private_value
    refute inspect(plan) =~ "authorization"
    refute inspect(plan) =~ "records.example.test"
  end

  defp catalog(name) do
    {:ok, catalog} =
      Catalog.new([
        %{
          "name" => name,
          "description" => "Looks up one customer.",
          "inputSchema" => %{
            "type" => "object",
            "properties" => %{"customer_id" => %{"type" => "string"}},
            "required" => ["customer_id"],
            "additionalProperties" => false
          }
        }
      ])

    catalog
  end

  defp flow_input do
    %{
      schema_version: FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "reception"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{provider: "morse", model: "morse"},
          model_inference: %{provider: "fixture", model: "test:scripted"},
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
          prompt: "Use records__lookup_customer to look up the customer.",
          tools: %{
            "records__lookup_customer" => %{
              type: "mcp",
              integration: "records",
              conversation_mode: "non_blocking",
              tool: "lookup_customer"
            }
          }
        }
      }
    }
  end

  defp invocation_input do
    %{
      flow: %{id: "support", revision: 7},
      initial_variables: %{},
      transport: %{type: "web"}
    }
  end

  defp registries(integrations) do
    %{
      host_tools: %{},
      mcp_integrations: integrations
    }
  end
end
