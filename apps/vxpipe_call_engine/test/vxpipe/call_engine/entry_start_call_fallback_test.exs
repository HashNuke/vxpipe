defmodule Vxpipe.CallEngine.EntryStartCallFallbackTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine
  alias Vxpipe.CallEngine.{CallInvocation, FlowDefinition, FlowDefinitionCompiler, RoomAuthority}
  alias Vxpipe.CallEngine.Command.AttachConnection
  alias Vxpipe.CallEngine.TestCallStartup
  alias Vxpipe.CallEngine.TestTransferConnection
  alias Vxpipe.CallEngine.MediaPolicy.Authority

  setup do
    plan = compile_plan()
    assert {:ok, room} = TestCallStartup.start_call(plan)
    [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    fallback = Map.fetch!(plan.participants, plan.entry_receiver)
    attach(plan, room, caller)
    await_menu(authority)
    %{plan: plan, room: room, authority: authority, caller: caller, fallback: fallback}
  end

  for early? <- [true, false] do
    @early early?
    test "timeout releases to the direct human binding (early attachment: #{early?})",
         %{plan: plan, room: room, authority: authority, fallback: fallback} do
      if @early, do: attach(plan, room, fallback)
      {_, activation, _} = :sys.get_state(authority).entry_run.binding
      send(authority, {:entry_key_wait_elapsed, activation})

      unless @early do
        assert %{entry_run: nil, startup_ready?: false} = :sys.get_state(authority)
        attach(plan, room, fallback)
      end

      assert_receive {:test_call_ready, room_id}, 2_000
      assert room_id == room.room_id
      assert RoomAuthority.input_admission(plan.tenant_id, room_id) == :open
      assert MapSet.member?(:sys.get_state(authority).participant_ids, fallback.participant_id)
    end

    test "mapped transfer retires the fallback human (early attachment: #{early?})",
         %{plan: plan, room: room, authority: authority, caller: caller, fallback: fallback} do
      if @early, do: attach(plan, room, fallback)

      assert {:ok, :started} =
               CallEngine.keypad_input(
                 plan.tenant_id,
                 room.room_id,
                 room.incarnation_id,
                 caller.participant_id,
                 "1",
                 %{source: :media_stream, event_id: "key-1"}
               )

      assert_receive {:test_call_ready, room_id}, 2_000
      assert room_id == room.room_id
      state = :sys.get_state(authority)
      alternate = Map.fetch!(plan.participants, "alternate")
      expected = MapSet.new([caller.participant_id, alternate.participant_id])
      assert state.participant_ids == expected
      assert Authority.snapshot(state.media_policy_authority).present_participant_ids == expected

      refute Enum.any?(state.connections, fn {_, c} ->
               c.participant_id == fallback.participant_id
             end)
    end
  end

  for outcome <- [:mapped, :direct] do
    @outcome outcome
    test "handles #{@outcome} after the fallback participant exits during the menu",
         %{plan: plan, room: room, authority: authority, caller: caller, fallback: fallback} do
      attach(plan, room, fallback)

      supervisor =
        Map.fetch!(:sys.get_state(authority).participant_supervisors, fallback.participant_id)

      assert :ok =
               CallEngine.RoomParticipantSupervisor.stop_participant(
                 room.incarnation_id,
                 supervisor
               )

      assert_receive {:vxpipe_connection_unavailable, :participant_unavailable}, 1_000
      refute_received {:vxpipe_connection_unavailable, :speech_to_text_unavailable}

      case @outcome do
        :mapped ->
          assert {:ok, :started} =
                   CallEngine.keypad_input(
                     plan.tenant_id,
                     room.room_id,
                     room.incarnation_id,
                     caller.participant_id,
                     "1",
                     %{source: :media_stream, event_id: "key-1"}
                   )

          assert_receive {:test_call_ready, _}, 2_000

        :direct ->
          monitor = Process.monitor(authority)
          {_, activation, _} = :sys.get_state(authority).entry_run.binding
          send(authority, {:entry_key_wait_elapsed, activation})

          assert_receive {:DOWN, ^monitor, :process, ^authority,
                          {:shutdown, {:startup_failure, :entry_start_failed}}},
                         2_000
      end
    end
  end

  defp compile_plan do
    room_id = "room-fallback-#{System.unique_integer([:positive, :monotonic])}"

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
          capabilities: %{
            model_inference: %{provider: "fixture", model: "test:scripted"}
          },
          tools: %{},
          transfers: []
        },
        "__entry__" => %{
          type: "entry",
          wait_for_key_ms: 1_000,
          on_no_key: "handoff",
          keypad_actions: %{
            caller: %{"1" => %{type: "transfer", participant: "alternate"}}
          }
        }
      },
      limits: %{max_duration_ms: 60_000}
    }

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "flow-fallback", revision: 1)

    assert {:ok, invocation} =
             CallInvocation.new(
               %{
                 flow: %{id: "flow-fallback", revision: 1},
                 initial_variables: %{},
                 transport: %{type: "web"}
               },
               tenant_id: "tenant-fallback",
               actor_id: "actor-fallback",
               call_id: "call-fallback-#{System.unique_integer([:positive, :monotonic])}",
               room_id: room_id
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})
    plan
  end

  defp attach(plan, room, participant) do
    assert {:ok, command} =
             AttachConnection.new(
               tenant_id: plan.tenant_id,
               actor_id: plan.actor_id,
               room_id: plan.room_id,
               incarnation_id: room.incarnation_id,
               participant_id: participant.participant_id,
               connection_id: participant.flow_key <> "-connection",
               deadline: DateTime.add(DateTime.utc_now(), 5, :second)
             )

    assert {:ok, _} = TestTransferConnection.attach(command, nil)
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
