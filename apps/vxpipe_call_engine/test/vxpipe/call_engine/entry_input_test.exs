defmodule Vxpipe.CallEngine.Entry.InputTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine
  alias Vxpipe.CallEngine.{CallInvocation, FlowDefinition, FlowDefinitionCompiler, RoomAuthority}
  alias Vxpipe.CallEngine.Command.AttachConnection
  alias Vxpipe.CallEngine.TestCallStartup
  alias Vxpipe.CallEngine.TestTransferConnection

  test "silent menu exposes phase open with an armed entry timer" do
    plan = compile_plan()
    assert {:ok, room} = start_room(plan)
    [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    attach(plan, room, caller, nil)
    await_menu(authority)

    state = :sys.get_state(authority)
    assert RoomAuthority.Entry.opening_phase(state) == :open
    assert %{binding: {_entry, activation, _}, timer: timer} = state.entry_run
    assert is_binary(activation)
    assert is_reference(timer)
  end

  test "input-only caller presses the mapped key and the retry sees transfer in progress" do
    plan = compile_plan()
    assert {:ok, room} = start_room(plan)
    [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    attach(plan, room, caller, nil)
    await_menu(authority)

    assert {:ok, :started} = press(plan, room, caller, "1")

    pending = :sys.get_state(authority).pending_participant_transfer
    assert pending.request.request_origin == :caller
    assert pending.request.trigger.pressed_by == :caller
    assert pending.request.trigger.key == "1"

    assert {:ok, {:ignored, :transfer_in_progress}} = press(plan, room, caller, "1")
  end

  test "unmapped key on the silent menu is ignored with the archived reason" do
    plan = compile_plan()
    assert {:ok, room} = start_room(plan)
    [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    attach(plan, room, caller, nil)
    await_menu(authority)

    assert {:ok, {:ignored, :no_matching_action}} = press(plan, room, caller, "9")

    assert_receive {:test_archive_fact,
                    %{
                      kind: :keypad_pressed,
                      payload: %{
                        "key" => "9",
                        "pressed_by" => "caller",
                        "outcome" => "ignored",
                        "reason" => "no_matching_action"
                      }
                    }},
                   2_000
  end

  test "a non-presser participant cannot trigger the entry transfer" do
    plan = compile_plan()
    assert {:ok, room} = start_room(plan)
    [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    agent = Map.fetch!(plan.participants, "alternate")
    attach(plan, room, caller, nil)
    await_menu(authority)

    assert {:ok, {:ignored, :no_matching_action}} = press(plan, room, agent, "1")
    assert :sys.get_state(authority).pending_participant_transfer == nil
  end

  test "silent timer elapse hands off directly to the human fallback" do
    plan = compile_plan()
    assert {:ok, room} = start_room(plan)
    [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    fallback = Map.fetch!(plan.participants, plan.entry_receiver)
    attach(plan, room, caller, nil)
    attach(plan, room, fallback, nil)
    await_menu(authority)

    {_, activation, _} = :sys.get_state(authority).entry_run.binding
    send(authority, {:entry_key_wait_elapsed, activation})

    assert_receive {:test_call_ready, room_id}, 2_000
    assert room_id == room.room_id
    assert RoomAuthority.input_admission(plan.tenant_id, room_id) == :open
    assert MapSet.member?(:sys.get_state(authority).participant_ids, fallback.participant_id)
  end

  defp start_room(plan) do
    TestCallStartup.start_call(plan,
      archive: [
        enabled: true,
        writer: {CallEngine.TestCollectingArchiveWriter, self()},
        maximum_pending_facts: 64,
        retry_delay_ms: 5,
        drain_timeout_ms: 1_000
      ]
    )
  end

  defp compile_plan do
    room_id = "room-entry-input-#{System.unique_integer([:positive, :monotonic])}"

    input = %{
      schema_version: FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "fallback"},
      wait_sounds: nil,
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{provider: "morse", model: "morse"},
          text_to_speech: %{provider: "morse", model: "morse"}
        }
      },
      call_variables: %{sections: %{}},
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "fallback" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "alternate" => %{
          type: "agent",
          prompt: "Answer clearly.",
          first_message: %{mode: "wait_for_input"},
          capabilities: %{model_inference: %{provider: "fixture", model: "test:scripted"}},
          tools: %{},
          transfers: []
        },
        "__entry__" => %{
          type: "entry",
          wait_for_key_ms: 1_000,
          on_no_key: "handoff",
          keypad_actions: %{caller: %{"1" => %{type: "transfer", participant: "alternate"}}}
        }
      },
      limits: %{max_duration_ms: 60_000}
    }

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "flow-entry-input", revision: 1)

    assert {:ok, invocation} =
             CallInvocation.new(
               %{
                 flow: %{id: "flow-entry-input", revision: 1},
                 initial_variables: %{},
                 transport: %{type: "web"}
               },
               tenant_id: "tenant-entry-input",
               actor_id: "actor-entry-input",
               call_id: "call-entry-input-#{System.unique_integer([:positive, :monotonic])}",
               room_id: room_id
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})
    plan
  end

  defp attach(plan, room, participant, output) do
    assert {:ok, command} =
             AttachConnection.new(
               tenant_id: plan.tenant_id,
               actor_id: plan.actor_id,
               room_id: plan.room_id,
               incarnation_id: room.incarnation_id,
               participant_id: participant.participant_id,
               connection_id: "#{participant.flow_key}-connection",
               deadline: DateTime.add(DateTime.utc_now(), 5, :second)
             )

    assert {:ok, _} = TestTransferConnection.attach(command, output)
  end

  defp press(plan, room, participant, key) do
    CallEngine.keypad_input(
      plan.tenant_id,
      room.room_id,
      room.incarnation_id,
      participant.participant_id,
      key,
      %{source: :media_stream, event_id: "key-#{System.unique_integer([:positive, :monotonic])}"}
    )
  end

  defp await_menu(authority, deadline \\ System.monotonic_time(:millisecond) + 2_000) do
    if :sys.get_state(authority).startup.status == :waiting_for_key do
      :ok
    else
      assert System.monotonic_time(:millisecond) < deadline, "Entry never began waiting"
      await_menu(authority, deadline)
    end
  end
end
