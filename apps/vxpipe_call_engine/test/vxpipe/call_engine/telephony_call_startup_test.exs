defmodule Vxpipe.CallEngine.TelephonyCallStartupTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine

  alias Vxpipe.CallEngine.{
    FlowDefinition,
    CallInvocation,
    FlowDefinitionCompiler,
    TestCallLifecycleTimer
  }

  test "starts a pinned telephony receive call through the ordinary room lifecycle" do
    plan = compile_plan()
    caller = Map.fetch!(plan.participants, plan.entry_caller)

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan,
               call_lifecycle: [
                 readiness_timeout_ms: 30_000,
                 idle_timeout_ms: 15_000,
                 timer: {TestCallLifecycleTimer, [observer: self()]}
               ]
             )

    assert_receive {:test_call_lifecycle_timer_scheduled, maximum_timer, 1_000}
    assert_receive {:test_call_lifecycle_timer_scheduled, _readiness_timer, 30_000}

    assert {:ok, participant} =
             CallEngine.participant_snapshot(plan.tenant_id, plan.room_id, caller.participant_id)

    assert participant.state == :joined
    assert participant.role == :human

    [{authority, _value}] =
      Registry.lookup(Vxpipe.CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})

    monitor = Process.monitor(authority)
    :ok = TestCallLifecycleTimer.fire(maximum_timer)

    assert_receive {:DOWN, ^monitor, :process, ^authority, {:shutdown, :maximum_duration_reached}}

    refute room.incarnation_id == ""
  end

  defp compile_plan do
    flow_input = %{
      schema_version: FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{provider: "morse", model: "morse"},
          model_inference: %{provider: "fixture", model: "google:test-model"},
          text_to_speech: %{provider: "morse", model: "morse"}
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
        "assistant" => %{
          type: "agent",
          prompt: "Help the caller.",
          first_message: %{mode: "wait_for_input"},
          tools: %{},
          transfers: []
        }
      },
      limits: %{max_duration_ms: 1_000}
    }

    assert {:ok, flow} =
             FlowDefinition.new(flow_input,
               resource_id: "inbound-phone",
               revision: 1
             )

    assert {:ok, invocation} =
             CallInvocation.new(
               %{
                 flow: %{id: "inbound-phone", revision: 1},
                 initial_variables: %{},
                 transport: %{type: "telephony"}
               },
               tenant_id: "tenant-phone",
               actor_id: "actor-phone",
               call_id: "call-phone",
               room_id: "room-phone-#{System.unique_integer([:positive])}"
             )

    registries = %{
      host_tools: %{}
    }

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, registries)
    plan
  end
end
