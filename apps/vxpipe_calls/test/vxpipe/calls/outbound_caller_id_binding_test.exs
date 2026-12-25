defmodule Vxpipe.Calls.OutboundCallerIdBindingTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.{FlowDefinition, CallInvocation}
  alias Vxpipe.Calls.{CallPlanCompiler, TestTelephonyServiceRepository}

  setup do
    tenant = String.duplicate("c", 16)
    {_module, bindings} = TestTelephonyServiceRepository.repository([%{key: tenant}])
    {:ok, snapshot} = TestTelephonyServiceRepository.resolve(bindings, tenant, "primary-phone")

    {:ok, invocation} =
      CallInvocation.new(
        %{
          flow: %{id: "hplan-pin", revision: 1},
          initial_variables: %{},
          transport: %{type: "web"}
        },
        tenant_id: tenant,
        actor_id: "actor",
        call_id: "call-pin",
        room_id: "room-pin"
      )

    options = [
      registries: %{host_tools: %{}},
      telephony_service_repository: {TestTelephonyServiceRepository, bindings}
    ]

    [tenant: tenant, snapshot: snapshot, invocation: invocation, options: options]
  end

  defp incoming_source do
    %{
      schema_version: FlowDefinition.schema_version(),
      name: "H plan pin",
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      wait_sounds: nil,
      defaults: %{
        model_type: "llm",
        capabilities: %{
          model_inference: %{provider: "fixture", model: "local"},
          text_to_speech: %{provider: "morse", model: "morse"},
          speech_to_text: %{provider: "morse", model: "morse"}
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{
            service: "primary-phone",
            mode: "receive",
            admission: "start_call",
            number: "+15550001000"
          }
        },
        "assistant" => %{
          type: "agent",
          prompt: "Help.",
          first_message: %{mode: "wait_for_input"},
          tools: %{},
          transfers: ["explicit", "symbolic"]
        },
        "explicit" => %{
          type: "human",
          connection: %{
            service: "primary-phone",
            mode: "dial",
            number: "+15550001001",
            caller_id: %{type: "number", number: "+15550009999"}
          }
        },
        "symbolic" => %{
          type: "human",
          connection: %{
            service: "primary-phone",
            mode: "dial",
            number: "+15550001002",
            caller_id: %{type: "incoming_number"}
          }
        }
      }
    }
  end

  defp outgoing_source do
    %{
      schema_version: FlowDefinition.schema_version(),
      name: "H plan outgoing pin",
      outgoing_call: %{callee: "customer", handled_by: "assistant"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          model_inference: %{provider: "fixture", model: "local"},
          text_to_speech: %{provider: "morse", model: "morse"},
          speech_to_text: %{provider: "morse", model: "morse"}
        }
      },
      participants: %{
        "customer" => %{
          type: "human",
          connection: %{service: "primary-phone", mode: "dial", number: "+15550001009"}
        },
        "assistant" => %{type: "agent", prompt: "Help.", tools: %{}, transfers: []}
      }
    }
  end

  test "pin sets staff outbound_from from explicit and incoming_number", data do
    assert {:ok, flow} =
             FlowDefinition.new(incoming_source(), resource_id: "hplan-pin", revision: 1)

    assert {:ok, plan} = CallPlanCompiler.compile(flow, data.invocation, data.options)
    assert Map.fetch!(plan.participants, "explicit").outbound_from == "+15550009999"
    assert Map.fetch!(plan.participants, "symbolic").outbound_from == "+15550001000"
    refute inspect(Map.fetch!(plan.participants, "explicit")) =~ "outbound_from"
  end

  test "pin sets initial outbound_from from service outbound_number", data do
    assert {:ok, flow} =
             FlowDefinition.new(outgoing_source(), resource_id: "hplan-out", revision: 1)

    invocation = %{data.invocation | flow_id: "hplan-out", flow_revision: 1}
    # FlowDefinition.new uses resource_id/revision, invocation must match
    assert {:ok, invocation2} =
             CallInvocation.new(
               %{
                 flow: %{id: "hplan-out", revision: 1},
                 initial_variables: %{},
                 transport: %{type: "telephony"}
               },
               tenant_id: data.tenant,
               actor_id: "actor",
               call_id: "call-out",
               room_id: "room-out"
             )

    _ = invocation
    assert {:ok, plan} = CallPlanCompiler.compile(flow, invocation2, data.options)
    assert Map.fetch!(plan.participants, "customer").outbound_from == "+15550001000"
  end

  test "pin allows missing staff caller_id during draft but rejects at preparation", data do
    source =
      incoming_source()
      |> put_in([:participants, "explicit", :connection], %{
        service: "primary-phone",
        mode: "dial",
        number: "+15550001001"
      })

    assert {:ok, flow} = FlowDefinition.new(source, resource_id: "hplan-pin", revision: 1)

    assert {:ok, plan} =
             CallPlanCompiler.compile(
               flow,
               data.invocation,
               Keyword.put(data.options, :draft_validation, true)
             )

    assert Map.fetch!(plan.participants, "explicit").outbound_from == nil

    assert {:error, err} = CallPlanCompiler.compile(flow, data.invocation, data.options)
    assert err.code == :telephony_caller_id_missing
    assert err.details["path"] == ["participants", "explicit", "connection", "caller_id"]
  end
end
