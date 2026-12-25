defmodule Vxpipe.CallEngine.Telephony.StaffLegRequestTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.{FlowDefinition, FlowDefinitionCompiler, CallInvocation}
  alias Vxpipe.CallEngine.Telephony.OutboundLegRequestResolver

  defp flow_with_staff(caller_id) do
    staff_conn = %{service: "primary-phone", mode: "dial", number: "+15550001001"}

    staff_conn =
      if is_nil(caller_id), do: staff_conn, else: Map.put(staff_conn, :caller_id, caller_id)

    %{
      schema_version: FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "reception"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          model_inference: %{provider: "fixture", model: "test"},
          text_to_speech: %{provider: "morse", model: "morse"},
          speech_to_text: %{provider: "morse", model: "morse"}
        }
      },
      call_variables: %{sections: %{}},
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
        "reception" => %{type: "agent", prompt: "Route.", tools: %{}, transfers: ["staff"]},
        "staff" => %{type: "human", connection: staff_conn}
      }
    }
  end

  defp compile_flow(source) do
    assert {:ok, flow} = FlowDefinition.new(source, resource_id: "hplan", revision: 1)

    assert {:ok, invocation} =
             CallInvocation.new(
               %{
                 flow: %{id: "hplan", revision: 1},
                 initial_variables: %{},
                 transport: %{type: "web"}
               },
               tenant_id: "t-hplan",
               actor_id: "a",
               call_id: "c-#{System.unique_integer([:positive])}",
               room_id: "r-#{System.unique_integer([:positive])}"
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})
    plan
  end

  test "staff explicit number pins outbound_from and resolver requires from" do
    plan = compile_flow(flow_with_staff(%{type: "number", number: "+15550009999"}))
    staff = Map.fetch!(plan.participants, "staff")
    assert staff.outbound_from == "+15550009999"

    assert {:ok, req} =
             OutboundLegRequestResolver.resolve(plan, %{staff | telephony_service: nil}, "rinc-1")

    assert req.from == "+15550009999"
    assert req.to == "+15550001001"
    assert Vxpipe.CallEngine.Telephony.OutboundLegRequest.valid?(req)
    refute inspect(req) =~ "from:"
    refute inspect(req) =~ "+15550009999"
    refute inspect(req) =~ "+15550001001"
    refute inspect(staff) =~ "outbound_from"
  end

  test "staff incoming_number resolves to incoming caller number" do
    plan = compile_flow(flow_with_staff(%{type: "incoming_number"}))
    staff = Map.fetch!(plan.participants, "staff")
    assert staff.outbound_from == "+15550001000"
    assert {:ok, req} = OutboundLegRequestResolver.resolve(plan, staff, "rinc-2")
    assert req.from == "+15550001000"
  end

  test "resolver rejects missing from without fallback" do
    plan = compile_flow(flow_with_staff(nil))
    staff = Map.fetch!(plan.participants, "staff")
    assert staff.outbound_from == nil

    assert {:error, :invalid_outbound_destination} =
             OutboundLegRequestResolver.resolve(plan, staff, "rinc-3")
  end
end
