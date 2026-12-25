defmodule Vxpipe.CallEngine.AgentTransferRoomTest do
  alias Vxpipe.AgentRuntime.TestDialogue
  use ExUnit.Case, async: false

  alias Vxpipe.AgentRuntime.{Message, ModelResponse, Protocol, ToolCall}

  alias Vxpipe.CallEngine
  alias Vxpipe.CallEngine.Archive.Fact
  alias Vxpipe.CallEngine.Flow.TransferHistory

  alias Vxpipe.CallEngine.{
    AgentActivationSupervisor,
    FlowDefinition,
    CallInvocation,
    CallVariables,
    FlowDefinitionCompiler,
    RoomAuthority,
    RoomParticipantSupervisor,
    TestCollectingArchiveWriter,
    TestSelectiveAgentRuntimeModelProvider,
    TestTextToSpeechTransport
  }

  alias Vxpipe.CallEngine.Command.{AttachConnection, SendText}

  alias Vxpipe.CallEngine.Event.{
    AgentTurnCompleted,
    AgentTurnFailed,
    TextOutput,
    ToolCallCompleted,
    ToolCallFailed
  }

  alias Vxpipe.CallEngine.Tool.Context
  alias Vxpipe.CallEngine.Tool.ParticipantTransfer.Request
  alias Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.Phase

  setup do
    original = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    agent_runtime =
      original
      |> Keyword.fetch!(:agent_runtime)
      |> Keyword.put(:implementation, :agent_runtime)
      |> Keyword.put(:fixture, {TestSelectiveAgentRuntimeModelProvider, [owner: self()]})

    Application.put_env(
      :vxpipe_call_engine,
      Vxpipe.CallEngine.Application,
      Keyword.put(original, :agent_runtime, agent_runtime)
    )

    on_exit(fn ->
      Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, original)
    end)

    :ok
  end

  @tag capture_log: true
  test "retiring an agent releases its TTS before its participant stops" do
    configure_text_to_speech(ready_on_start: true)
    plan = compile_plan(text_to_speech: true)
    {:ok, room} = CallEngine.TestCallStartup.start_call(plan, archive: archive_options())
    attach_caller(plan, room, Map.fetch!(plan.participants, "caller"))
    authority = room_authority(plan)
    state = :sys.get_state(authority)
    assert state.startup_ready?
    agent = state.text_to_speech_capability.participant_id
    voice = state.text_to_speech_capability.pid
    monitor = Process.monitor(voice)

    :sys.replace_state(authority, fn state ->
      CallEngine.RoomAuthority.ParticipantLifecycle.retire(agent, state)
    end)

    assert_receive {:DOWN, ^monitor, :process, ^voice, _}, 2_000
    # The text agent's own departure notice, and no second one from its voice.
    assert_receive {:vxpipe_connection_unavailable, :agent_unavailable}, 2_000
    refute_receive {:vxpipe_connection_unavailable, :agent_unavailable}, 300
    assert :sys.get_state(authority).text_to_speech_capability == nil
  end

  test "unexpected agent loss after startup records the crash and tells the caller" do
    configure_text_to_speech(ready_on_start: true)
    plan = compile_plan(text_to_speech: true)
    {:ok, room} = CallEngine.TestCallStartup.start_call(plan, archive: archive_options())
    attach_caller(plan, room, Map.fetch!(plan.participants, "caller"))
    authority = room_authority(plan)
    state = :sys.get_state(authority)
    assert state.startup_ready?
    agent = state.text_to_speech_capability.participant_id
    voice = state.text_to_speech_capability.pid
    monitor = Process.monitor(voice)
    Process.exit(GenServer.whereis(Map.fetch!(state.participant_supervisors, agent)), :kill)
    assert_receive {:DOWN, ^monitor, :process, ^voice, _}, 2_000

    assert_receive {:test_archive_fact,
                    %Fact{
                      kind: :participant_left,
                      participant_id: ^agent,
                      payload: %{"reason" => reason}
                    }},
                   2_000

    assert reason == "killed"
    # One notice. The dead agent's queued TTS DOWN must not repeat it.
    assert_receive {:vxpipe_connection_unavailable, :agent_unavailable}, 2_000
    refute_receive {:vxpipe_connection_unavailable, :agent_unavailable}, 300
    after_loss = :sys.get_state(authority)
    refute Map.has_key?(after_loss.participant_supervisors, agent)
    assert after_loss.text_to_speech_capability == nil
    refute_received {:vxpipe_connection_unavailable, :call_start_failed}
    refute_received {:vxpipe_connection_unavailable, :participant_unavailable}
  end

  @tag capture_log: true
  test "unexpected destination agent loss during initial voice readiness fails Entry" do
    configure_text_to_speech()
    plan = compile_plan(text_to_speech: true)
    {:ok, room} = CallEngine.TestCallStartup.start_call(plan, archive: archive_options())
    attach_caller_connection(plan, room, Map.fetch!(plan.participants, "caller"))
    assert_receive {:test_tts_transport_started, _, _}, 2_000
    authority = room_authority(plan)
    monitor = Process.monitor(authority)
    refute :sys.get_state(authority).startup_ready?
    agent = Map.fetch!(plan.participants, "reception").participant_id
    key = {:participant_supervisor, plan.tenant_id, plan.room_id, agent}
    assert [{participant, _}] = Registry.lookup(CallEngine.RoomRegistry, key)
    Process.exit(participant, :kill)

    assert_receive {:DOWN, ^monitor, :process, ^authority,
                    {:shutdown, {:startup_failure, :entry_start_failed}}},
                   5_000

    refute_received {:test_archive_fact, %Fact{kind: :participant_left, participant_id: ^agent}}
  end

  test "caller keypad writes under the active activation, then transfers and switches actions" do
    plan = compile_plan(keypad: true)
    caller = Map.fetch!(plan.participants, "caller")
    reception = Map.fetch!(plan.participants, "reception")
    {:ok, room} = CallEngine.TestCallStartup.start_call(plan, archive: archive_options())
    attach_command = attach_caller(plan, room, caller)

    press = fn key, event ->
      keypad_press(attach_command, key, event)
    end

    assert {:ok, :applied} = press.("1", "stream:1")
    assert {:ok, :applied} = press.("1", "stream:2")

    assert_receive {:test_archive_fact,
                    %CallVariables.UpdateSnapshot{
                      source: :dtmf,
                      event_id: "stream:1",
                      participant_id: participant,
                      activation_id: activation_id,
                      global_revision: 1,
                      sections: %{
                        "order" => %{
                          value: %{"callback" => %{"requested" => true, "label" => "keep"}}
                        }
                      }
                    }},
                   1_000

    assert {participant, activation_id} == {reception.participant_id, reception.activation_id}
    refute_receive {:test_archive_fact, %CallVariables.UpdateSnapshot{event_id: "stream:2"}}, 50

    assert_receive {:test_archive_fact,
                    %Fact{
                      kind: :keypad_pressed,
                      activation_id: activation,
                      payload: %{
                        "outcome" => "applied",
                        "event_id" => "stream:1",
                        "action" => %{"type" => "variable"}
                      }
                    }}

    assert activation == reception.activation_id
    assert {:ok, :started} = press.("6", "stream:3")

    assert_receive {:test_archive_fact,
                    %Fact{
                      kind: :participant_transfer_completed,
                      tool_call_id: nil,
                      payload: %{
                        "trigger" => %{
                          "type" => "dtmf",
                          "key" => "6",
                          "pressed_by" => "caller",
                          "event_id" => "stream:3"
                        }
                      }
                    }},
                   2_000

    assert {:ok, {:ignored, :no_matching_action}} = press.("1", "stream:4")

    assert_receive {:test_archive_fact,
                    %Fact{
                      kind: :keypad_pressed,
                      payload: %{"outcome" => "ignored", "reason" => "no_matching_action"}
                    }}

    refute_received {:vxpipe_event, %ToolCallCompleted{}}
  end

  test "an unavailable transfer supervisor archives the failed keypad press exactly once" do
    plan = compile_plan(keypad: true)
    {:ok, room} = CallEngine.TestCallStartup.start_call(plan, archive: archive_options())
    caller = plan.participants["caller"]
    attach_command = attach_caller(plan, room, caller)

    [{supervisor, _}] =
      Registry.lookup(
        CallEngine.RoomRegistry,
        {:room_incarnation, plan.tenant_id, plan.room_id, room.incarnation_id}
      )

    assert :ok =
             Supervisor.terminate_child(
               supervisor,
               {CallEngine.RoomTransferSupervisor, room.incarnation_id}
             )

    assert {:ok, {:failed, :unavailable}} =
             keypad_press(attach_command, "6", "unavailable:6")

    assert_receive {:test_archive_fact,
                    %Fact{
                      kind: :participant_transfer_failed,
                      payload: %{
                        "cause" => "preparation_supervisor_unavailable",
                        "trigger" => %{"event_id" => "unavailable:6"}
                      }
                    }},
                   1_000

    assert_receive {:test_archive_fact,
                    %Fact{
                      kind: :keypad_pressed,
                      payload: %{
                        "outcome" => "failed",
                        "event_id" => "unavailable:6",
                        "reason" => "preparation_supervisor_unavailable"
                      }
                    }},
                   1_000

    refute_receive {:test_archive_fact,
                    %Fact{kind: :keypad_pressed, payload: %{"event_id" => "unavailable:6"}}},
                   100
  end

  for ending <- [:preparation_failure, :caller_hangup] do
    @ending ending
    test "a keypad transfer archives the original press when it ends in #{ending}" do
      plan = compile_plan(keypad: true, billing_model: "test:blocked-unavailable")
      {:ok, room} = CallEngine.TestCallStartup.start_call(plan, archive: archive_options())
      caller = plan.participants["caller"]
      attach_command = attach_caller(plan, room, caller)

      assert {:ok, :started} =
               keypad_press(attach_command, "6", "failed:6")

      assert_receive {:test_agent_runtime_model_preparing, preparer}, 2_000
      on_exit(fn -> send(preparer, :release_test_agent_runtime_model) end)

      assert_receive {:test_archive_fact,
                      %Fact{
                        kind: :participant_transfer_started,
                        occurred_at: started,
                        payload: %{"trigger" => %{"type" => "dtmf"}}
                      }}

      if @ending == :caller_hangup do
        assert :ok = CallEngine.end_call(plan.tenant_id, plan.room_id, room.incarnation_id)
      else
        send(preparer, :release_test_agent_runtime_model)
      end

      assert_receive {:test_archive_fact,
                      %Fact{
                        kind: :participant_transfer_failed,
                        payload: %{"cause" => reason, "trigger" => %{"event_id" => "failed:6"}}
                      }},
                     2_000

      assert_receive {:test_archive_fact,
                      %Fact{
                        kind: :keypad_pressed,
                        occurred_at: pressed,
                        payload: %{
                          "outcome" => "failed",
                          "event_id" => "failed:6",
                          "reason" => ^reason
                        }
                      }}

      assert DateTime.compare(pressed, started) != :gt
    end
  end

  test "a participant from a plan published before keypad actions ignores a press" do
    plan = compile_plan()

    plan = %{
      plan
      | participants:
          Map.update!(plan.participants, "reception", &Map.delete(&1, :keypad_actions))
    }

    {:ok, room} = CallEngine.TestCallStartup.start_call(plan, archive: archive_options())
    caller = plan.participants["caller"]
    attach_command = attach_caller(plan, room, caller)

    assert {:ok, {:ignored, :no_matching_action}} =
             keypad_press(attach_command, "1", "legacy:1")
  end

  test "a tampered keypad plan cannot grant a transfer or a variable write" do
    plan = compile_plan(keypad: true)
    owner = plan.participants["reception"]

    owner = %{
      owner
      | transfers: [],
        variable_permissions: %{owner.variable_permissions | grants: %{}}
    }

    plan = %{plan | participants: Map.put(plan.participants, "reception", owner)}
    {:ok, room} = CallEngine.TestCallStartup.start_call(plan, archive: archive_options())
    caller = plan.participants["caller"]
    attach_command = attach_caller(plan, room, caller)

    for {key, reason} <- [{"6", :rejected}, {"1", :call_variables_forbidden}] do
      assert {:ok, {:failed, ^reason}} =
               keypad_press(attach_command, key, key)

      assert_receive {:test_archive_fact,
                      %Fact{
                        kind: :keypad_pressed,
                        payload: %{"outcome" => "failed", "event_id" => ^key}
                      }}
    end

    refute_received {:test_archive_fact,
                     %Fact{
                       kind: :participant_transfer_started,
                       payload: %{"trigger" => %{"type" => "dtmf"}}
                     }}
  end

  test "a corrupt stored plan fails before room allocation" do
    plan = compile_plan()
    invalid = %{plan | agent_protocol: %{"version" => "legacy", "prompts" => %{}}}

    assert {:error,
            %CallEngine.Error{
              code: :unsupported_call_plan,
              details: %{"path" => ["agent_protocol"]}
            }} = CallEngine.start_call(invalid)

    assert [] == Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
  end

  test "an allowlisted tool call commits control to the destination agent" do
    plan = compile_plan()
    caller = Map.fetch!(plan.participants, "caller")
    reception = Map.fetch!(plan.participants, "reception")
    billing = Map.fetch!(plan.participants, "billing")

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call(plan, archive: archive_options())

    variables = CallVariables.whereis(room.incarnation_id)

    attach_caller(plan, room, caller)

    assert [{source_activation, _value}] =
             Registry.lookup(
               Vxpipe.CallEngine.RoomRegistry,
               {:agent_activation, reception.activation_id, :supervisor}
             )

    source_capability =
      AgentActivationSupervisor.whereis_child(reception.activation_id, :coordinator)

    assert is_pid(source_capability)
    source_monitor = Process.monitor(source_activation)

    transfer_command = send_command(plan, room, caller, "Please transfer me.")
    assert :ok = CallEngine.TestTransferConnection.send_text(transfer_command)

    assert_receive {:test_agent_runtime_stream, source_provider, source_request}

    assert [%Message{role: :system, content: instructions} | _history] =
             source_request.messages

    assert instructions == system_prompt(plan, "reception")

    assert Enum.map(source_request.tools, & &1.name) == ["transfer"]

    assert {:ok, transfer_call} =
             ToolCall.new(
               id: "transfer-to-billing",
               name: "transfer",
               arguments: %{"destination" => "billing"}
             )

    assert {:ok, response} = ModelResponse.new(text: "", tool_calls: [transfer_call])
    send(source_provider, {:test_agent_runtime_response, {:ok, response}})

    assert_receive {:DOWN, ^source_monitor, :process, ^source_activation, _reason}, 2_000

    assert_receive {:vxpipe_event,
                    %ToolCallCompleted{
                      tool_call_id: "transfer-to-billing",
                      name: "transfer",
                      result: %{
                        "destination" => "billing",
                        "status" => "completed"
                      }
                    }},
                   2_000

    assert_archived_transfer(
      :participant_transfer_started,
      reception,
      caller,
      billing,
      "transfer-to-billing",
      %{}
    )

    assert_archived_transfer(
      :participant_transfer_completed,
      reception,
      caller,
      billing,
      "transfer-to-billing",
      %{"outcome" => "completed"}
    )

    assert is_pid(AgentActivationSupervisor.whereis_child(billing.activation_id, :session))
    assert CallVariables.whereis(room.incarnation_id) == variables

    snapshot = RoomAuthority.snapshot(plan.tenant_id, plan.room_id)
    assert snapshot.tenant_id == room.tenant_id
    assert snapshot.room_id == room.room_id
    assert snapshot.incarnation_id == room.incarnation_id

    authority = room_authority(plan)
    state = :sys.get_state(authority)
    assert state.participant_transfer_runtime.plan.entry_caller == plan.entry_caller
    assert state.participant_transfer_runtime.plan.entry_receiver == plan.entry_receiver

    send(
      authority,
      {:vxpipe_capability_text, source_capability, transfer_command,
       "This stale source output must be ignored."}
    )

    refute_receive {:vxpipe_event,
                    %TextOutput{text: "This stale source output must be ignored."}},
                   100

    assert {:error, %Vxpipe.CallEngine.Error{code: :participant_not_found}} =
             CallEngine.participant_snapshot(
               plan.tenant_id,
               plan.room_id,
               reception.participant_id
             )

    assert {:ok, destination_snapshot} =
             CallEngine.participant_snapshot(plan.tenant_id, plan.room_id, billing.participant_id)

    assert destination_snapshot.participant_id == billing.participant_id

    assert :ok =
             CallEngine.TestTransferConnection.send_text(
               send_command(plan, room, caller, "Can you help with billing?")
             )

    {destination_provider, _destination_request} =
      receive_request_for_prompt(
        "Handle billing requests.",
        plan.agent_protocol,
        Map.fetch!(plan.participants, "billing").participant_id
      )

    assert {:ok, destination_response} =
             ModelResponse.new(text: TestDialogue.speaker("I can help with billing."))

    send(destination_provider, {:test_agent_runtime_response, {:ok, destination_response}})
  end

  test "modern transfer pins its prompt and decoder and recovers speech after a rejected reply" do
    configure_text_to_speech(ready_on_start: true)
    directory = Path.join(System.tmp_dir!(), unique_id("vxpipe-transfer-prompts"))
    File.cp_r!(Application.app_dir(:vxpipe_agent_runtime, "priv/prompts"), directory)
    on_exit(fn -> File.rm_rf!(directory) end)
    prompt_path = Path.join(directory, "llm-dialogue-system.md")
    packaged = File.read!(prompt_path)
    pinned_marker = unique_id("Published transfer contract")
    File.write!(prompt_path, packaged <> "\n" <> pinned_marker <> "\n")
    {:ok, protocol} = Protocol.capture(directory)
    File.write!(prompt_path, packaged <> "\nEdited after publication marker.\n")
    {:ok, edited} = Protocol.capture(directory)
    refute edited == protocol

    {:ok, plan} =
      compile_plan(text_to_speech: true, transfer_history: %{mode: "all_spoken"})
      |> CallEngine.AgentProtocol.pin(protocol)

    caller = Map.fetch!(plan.participants, "caller")
    billing = Map.fetch!(plan.participants, "billing")
    {:ok, room} = CallEngine.TestCallStartup.start_call(plan)
    sink = start_supervised!({CallEngine.TestAudioOutputSink, observer: self()})

    {:ok, attachment} =
      AttachConnection.new(
        tenant_id: plan.tenant_id,
        actor_id: plan.actor_id,
        room_id: plan.room_id,
        incarnation_id: room.incarnation_id,
        participant_id: caller.participant_id,
        connection_id: "connection-transfer",
        deadline: future_deadline()
      )

    {:ok, _attached} = CallEngine.TestTransferConnection.attach(attachment, sink)
    CallEngine.TestCallStartup.await_ready(room.room_id)
    assert_receive {:test_tts_transport_started, source_voice, _}

    :ok =
      CallEngine.TestTransferConnection.send_text(
        send_command(plan, room, caller, "Please transfer me.")
      )

    {source, source_request} =
      receive_request_for_prompt(
        "Route callers safely.",
        protocol,
        Map.fetch!(plan.participants, "reception").participant_id
      )

    assert source_request.reply_protocol == :mode_message_v1
    assert hd(source_request.messages).content =~ pinned_marker
    refute hd(source_request.messages).content =~ "Edited after publication marker"

    {:ok, call} =
      ToolCall.new(
        id: "modern-pinned-transfer",
        name: "transfer",
        arguments: %{"destination" => "billing"}
      )

    {:ok, response} = ModelResponse.new(text: "", tool_calls: [call])
    send(source, {:test_agent_runtime_response, {:ok, response}})

    assert_receive {:vxpipe_event, %ToolCallCompleted{tool_call_id: "modern-pinned-transfer"}},
                   2_000

    assert_receive {:test_tts_transport_started, destination_voice, _}
    assert destination_voice != source_voice

    invalid = send_command(plan, room, caller, "Can billing help?")
    :ok = CallEngine.TestTransferConnection.send_text(invalid)

    {destination, request} =
      receive_request_for_prompt("Handle billing requests.", protocol, billing.participant_id)

    assert request.reply_protocol == :mode_message_v1
    {:ok, pinned} = Protocol.instructions(protocol, "Handle billing requests.", :llm)

    expected =
      pinned <>
        "\n\nCurrent agent participant_id: " <> JSON.encode!(billing.participant_id) <> "."

    assert hd(request.messages).content == expected
    assert expected =~ pinned_marker
    refute expected =~ "Edited after publication marker"
    {:ok, response} = ModelResponse.new(text: "Unstructured prose must be rejected.")
    send(destination, {:test_agent_runtime_response, {:ok, response}})
    correlation = invalid.correlation_id

    assert_receive {:vxpipe_event,
                    %AgentTurnFailed{correlation_id: ^correlation, reason: :invalid_response}}

    refute_received {:test_tts_control, ^destination_voice, _}

    resumed = send_command(plan, room, caller, "Please try again.")
    :ok = CallEngine.TestTransferConnection.send_text(resumed)

    {destination, recovered} =
      receive_request_for_prompt("Handle billing requests.", protocol, billing.participant_id)

    assert recovered.reply_protocol == :mode_message_v1
    assert hd(recovered.messages).content == expected

    refute Enum.any?(
             recovered.messages,
             &(&1.role == :assistant and &1.content =~ "Unstructured prose")
           )

    {:ok, response} =
      ModelResponse.new(
        text:
          ~s({"type":"participant_message","participant_id":"agent","agent_mode":"speaker","message":"Billing can help."})
      )

    send(destination, {:test_agent_runtime_response, {:ok, response}})
    assert_receive {:test_tts_control, ^destination_voice, speak}
    assert JSON.decode!(speak) == %{"type" => "Speak", "text" => "Billing can help."}
    complete_spoken_response(destination_voice, sink, "modern-billing", resumed.correlation_id)
    correlation = resumed.correlation_id
    participant_id = billing.participant_id

    assert_receive {:vxpipe_event,
                    %AgentTurnCompleted{
                      correlation_id: ^correlation,
                      participant_id: ^participant_id
                    }}

    [{activation, _value}] =
      Registry.lookup(
        CallEngine.RoomRegistry,
        {:agent_activation, billing.activation_id, :supervisor}
      )

    session = AgentActivationSupervisor.whereis_child(billing.activation_id, :session)
    monitor = Process.monitor(session)
    :ok = Supervisor.terminate_child(activation, :session)
    assert_receive {:DOWN, ^monitor, :process, ^session, :shutdown}
    {:ok, replacement} = Supervisor.restart_child(activation, :session)
    assert replacement != session

    restarted = send_command(plan, room, caller, "Are you still there?")
    :ok = CallEngine.TestTransferConnection.send_text(restarted)

    {destination, request} =
      receive_request_for_prompt("Handle billing requests.", protocol, billing.participant_id)

    assert request.reply_protocol == :mode_message_v1
    assert hd(request.messages).content == expected

    {:ok, response} =
      ModelResponse.new(
        text:
          ~s({"type":"participant_message","participant_id":"agent","agent_mode":"speaker","message":"Still here."})
      )

    send(destination, {:test_agent_runtime_response, {:ok, response}})
    assert_receive {:test_tts_control, ^destination_voice, speak}
    assert JSON.decode!(speak) == %{"type" => "Speak", "text" => "Still here."}

    complete_spoken_response(
      destination_voice,
      sink,
      "restarted-billing",
      restarted.correlation_id
    )

    correlation = restarted.correlation_id

    assert_receive {:vxpipe_event,
                    %AgentTurnCompleted{
                      correlation_id: ^correlation,
                      participant_id: ^participant_id
                    }}
  end

  test "an old all_spoken plan starts the destination agent with a fresh conversation" do
    plan = compile_plan()

    plan =
      put_in(plan.participants["billing"].transfer_history, %TransferHistory{
        mode: :all_spoken,
        turns: nil
      })

    caller = Map.fetch!(plan.participants, "caller")

    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call(plan)
    attach_caller(plan, room, caller)

    remembered = send_command(plan, room, caller, "Remember invoice 17.")
    assert :ok = CallEngine.TestTransferConnection.send_text(remembered)
    reply_to_next_request("This generated answer was not played.")

    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: remembered_correlation}},
                   2_000

    assert remembered_correlation == remembered.correlation_id

    transfer = send_command(plan, room, caller, "Please transfer me to billing.")
    assert :ok = CallEngine.TestTransferConnection.send_text(transfer)

    assert_receive {:test_agent_runtime_stream, source_provider, _source_request}

    assert {:ok, transfer_call} =
             ToolCall.new(
               id: "all-spoken-transfer",
               name: "transfer",
               arguments: %{"destination" => "billing"}
             )

    assert {:ok, response} = ModelResponse.new(text: "", tool_calls: [transfer_call])
    send(source_provider, {:test_agent_runtime_response, {:ok, response}})

    assert_receive {:vxpipe_event, %ToolCallCompleted{tool_call_id: "all-spoken-transfer"}},
                   2_000

    current = send_command(plan, room, caller, "Can you see what I told reception?")
    assert :ok = CallEngine.TestTransferConnection.send_text(current)

    {_destination_provider, destination_request} =
      receive_request_for_prompt(
        "Handle billing requests.",
        plan.agent_protocol,
        Map.fetch!(plan.participants, "billing").participant_id
      )

    assert Enum.map(destination_request.messages, &{&1.role, &1.content}) == [
             {:system, system_prompt(plan, "billing")},
             {:user,
              JSON.encode!(%{
                "type" => "participant_message",
                "participant_id" => caller.participant_id,
                "agent_mode" => "listener",
                "message" => "Can you see what I told reception?"
              })}
           ]
  end

  test "confirmed speech from the previous agent stays out of the destination model request" do
    configure_text_to_speech(ready_on_start: true)
    plan = compile_plan(transfer_history: %{mode: "all_spoken"}, text_to_speech: true)
    caller = Map.fetch!(plan.participants, "caller")
    reception = Map.fetch!(plan.participants, "reception")
    {:ok, room} = CallEngine.TestCallStartup.start_call(plan)
    sink = start_supervised!({CallEngine.TestAudioOutputSink, observer: self()})

    {:ok, attach} =
      AttachConnection.new(
        tenant_id: plan.tenant_id,
        actor_id: plan.actor_id,
        room_id: plan.room_id,
        incarnation_id: room.incarnation_id,
        participant_id: caller.participant_id,
        connection_id: "connection-transfer",
        deadline: future_deadline()
      )

    assert {:ok, _} = CallEngine.TestTransferConnection.attach(attach, sink)
    CallEngine.TestCallStartup.await_ready(room.room_id)
    assert_receive {:test_tts_transport_started, voice, _}
    first = send_command(plan, room, caller, "Please confirm invoice 17.")
    assert :ok = CallEngine.TestTransferConnection.send_text(first)

    {source, _} =
      receive_request_for_prompt(reception.prompt, plan.agent_protocol, reception.participant_id)

    {:ok, response} = ModelResponse.new(text: TestDialogue.speaker("Invoice 17 is confirmed."))
    send(source, {:test_agent_runtime_response, {:ok, response}})
    assert_receive {:test_tts_control, ^voice, speak}
    assert JSON.decode!(speak)["text"] == "Invoice 17 is confirmed."
    assert_receive {:test_tts_control, ^voice, _flush}

    TestTextToSpeechTransport.deliver_control(
      voice,
      ~s({"type":"SpeechStarted","speech_id":"confirmed-invoice"})
    )

    TestTextToSpeechTransport.deliver_audio(voice, <<1, 0, 2, 0>>)

    assert_receive {:test_audio_output, ^sink,
                    %{audio_scope: :conversation, correlation_id: turn}}

    TestTextToSpeechTransport.deliver_control(
      voice,
      ~s({"type":"SpeechMetadata","speech_id":"confirmed-invoice"})
    )

    assert_receive {:test_audio_output_finish, ^sink, ^turn}
    assert :ok = CallEngine.TestAudioOutputSink.playback_started(sink)
    assert :ok = CallEngine.TestAudioOutputSink.playback_completed(sink)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: first_correlation}}
    assert first_correlation == first.correlation_id

    assert :ok =
             CallEngine.TestTransferConnection.send_text(
               send_command(plan, room, caller, "Transfer me to billing.")
             )

    {source, _} =
      receive_request_for_prompt(reception.prompt, plan.agent_protocol, reception.participant_id)

    {:ok, call} =
      ToolCall.new(
        id: "spoken-source-transfer",
        name: "transfer",
        arguments: %{"destination" => "billing"}
      )

    {:ok, response} = ModelResponse.new(text: "", tool_calls: [call])
    send(source, {:test_agent_runtime_response, {:ok, response}})

    assert_receive {:vxpipe_event, %ToolCallCompleted{tool_call_id: "spoken-source-transfer"}},
                   2_000

    assert :ok =
             CallEngine.TestTransferConnection.send_text(
               send_command(plan, room, caller, "What did reception confirm?")
             )

    {destination, request} =
      receive_request_for_prompt(
        "Handle billing requests.",
        plan.agent_protocol,
        Map.fetch!(plan.participants, "billing").participant_id
      )

    assert Enum.map(request.messages, & &1.role) == [:system, :user]

    latest = JSON.decode!(List.last(request.messages).content)
    assert latest["participant_id"] == caller.participant_id
    assert latest["agent_mode"] == "listener"

    {:ok, response} =
      ModelResponse.new(text: TestDialogue.speaker("Reception confirmed invoice 17."))

    send(destination, {:test_agent_runtime_response, {:ok, response}})
  end

  for {outcome, destination_mode} <- [
        {:drained, :llm},
        {:expired, :llm},
        {:drained, :speech_to_speech}
      ] do
    @announcement_outcome outcome
    @destination_mode destination_mode
    @tag :protected_announcement
    test "#{@announcement_outcome} announcement playback hands off to the #{@destination_mode} destination" do
      configure_text_to_speech(ready_on_start: true)

      plan =
        compile_plan(
          transfer_history: %{mode: "all_spoken"},
          text_to_speech: true,
          billing_mode: @destination_mode
        )

      caller = Map.fetch!(plan.participants, "caller")
      reception = Map.fetch!(plan.participants, "reception")
      {:ok, room} = CallEngine.TestCallStartup.start_call(plan, archive: archive_options())
      sink = start_supervised!({CallEngine.TestAudioOutputSink, observer: self()})

      {:ok, attachment} =
        AttachConnection.new(
          tenant_id: plan.tenant_id,
          actor_id: plan.actor_id,
          room_id: plan.room_id,
          incarnation_id: room.incarnation_id,
          participant_id: caller.participant_id,
          connection_id: "connection-transfer",
          deadline: future_deadline()
        )

      assert {:ok, _} = CallEngine.TestTransferConnection.attach(attachment, sink)
      CallEngine.TestCallStartup.await_ready(room.room_id)
      assert_receive {:test_tts_transport_started, voice, %{url: url}}
      assert URI.decode_query(URI.parse(url).query)["model"] == "flux-test-voice"
      assert reception.model_type == :llm
      assert_received {:test_audio_output_drain, ^sink}
      assert :ok = GenServer.call(sink, {:defer_drain, true})
      command = send_command(plan, room, caller, "Please transfer me.")
      assert :ok = CallEngine.TestTransferConnection.send_text(command)

      {source, _} =
        receive_request_for_prompt(
          reception.prompt,
          plan.agent_protocol,
          reception.participant_id
        )

      announcement = "I’ll connect you to billing."

      {:ok, call} =
        ToolCall.new(
          id: "announce-transfer",
          name: "transfer",
          arguments: %{"destination" => "billing", "announcement" => announcement}
        )

      {:ok, response} = ModelResponse.new(text: "", tool_calls: [call])
      send(source, {:test_agent_runtime_response, {:ok, response}})
      assert_receive {:test_tts_control, ^voice, speak}
      assert JSON.decode!(speak)["text"] == announcement
      authority = room_authority(plan)
      request = :sys.get_state(authority).action_announcement.request
      complete_spoken_response(voice, sink, "transfer-announcement", request.correlation_id)
      assert_receive {:test_audio_output_drain, ^sink}, 1_000
      assert :ok = GenServer.call(sink, {:defer_drain, false})

      if @announcement_outcome == :expired do
        send(authority, {:announcement_deadline, request.output_id})
        _ = :sys.get_state(authority)
      end

      assert :ok = GenServer.call(sink, :complete_drain)
      assert_receive {:vxpipe_event, %ToolCallCompleted{tool_call_id: "announce-transfer"}}, 2_000
      assert_destination_response(@destination_mode, plan, room, caller, sink)
      assert_receive {:test_archive_fact, %Fact{kind: :participant_transfer_completed}}, 2_000

      source_id = reception.participant_id

      if @announcement_outcome == :drained do
        assert_received {:test_archive_fact,
                         %Fact{
                           kind: :agent_output_delivered,
                           participant_id: ^source_id,
                           payload: %{"text" => ^announcement}
                         }}
      else
        refute_received {:test_archive_fact, %Fact{kind: :agent_output_delivered}}
      end
    end
  end

  defp assert_destination_response(:llm, plan, room, caller, _sink) do
    command = send_command(plan, room, caller, "Can you help?")
    assert :ok = CallEngine.TestTransferConnection.send_text(command)

    {_provider, request} =
      receive_request_for_prompt(
        "Handle billing requests.",
        plan.agent_protocol,
        Map.fetch!(plan.participants, "billing").participant_id
      )

    assert Enum.map(request.messages, & &1.role) == [:system, :user]
  end

  defp assert_destination_response(:speech_to_speech, plan, _room, _caller, sink) do
    billing = Map.fetch!(plan.participants, "billing")
    assert billing.model_type == :speech_to_speech
    assert billing.capabilities.speech_to_speech.model == "morse-duplex"
    id = billing.participant_id

    assert_receive {:vxpipe_event,
                    %Vxpipe.CallEngine.Event.AgentSpeechStarted{
                      participant_id: ^id,
                      correlation_id: turn
                    }},
                   5_000

    assert_receive {:test_audio_output, ^sink,
                    %{
                      participant_id: ^id,
                      audio_scope: :conversation,
                      correlation_id: audio_turn,
                      payload: first,
                      channels: channels,
                      sample_rate: rate
                    }},
                   5_000

    duration =
      greeting_duration(sink, id, audio_turn, div(byte_size(first) * 1_000, channels * rate * 2))

    assert duration > 0
    assert :ok = CallEngine.TestAudioOutputSink.settle_playback(sink, audio_turn, duration)

    assert_receive {:vxpipe_event,
                    %TextOutput{
                      participant_id: ^id,
                      correlation_id: ^turn,
                      text: "HI",
                      will_be_spoken: true
                    }},
                   5_000
  end

  defp greeting_duration(sink, id, turn, duration) do
    receive do
      {:test_audio_output, ^sink,
       %{
         participant_id: ^id,
         audio_scope: :conversation,
         correlation_id: ^turn,
         payload: pcm,
         channels: channels,
         sample_rate: rate
       }} ->
        greeting_duration(
          sink,
          id,
          turn,
          duration + div(byte_size(pcm) * 1_000, channels * rate * 2)
        )

      {:test_audio_output_finish, ^sink, ^turn} ->
        duration
    after
      5_000 -> flunk("The native greeting did not finish playing")
    end
  end

  test "a previously prepared selected transfer binding accepts its bounded private reason" do
    plan = legacy_selected_plan()
    caller = Map.fetch!(plan.participants, "caller")
    reception = Map.fetch!(plan.participants, "reception")

    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call(plan)
    attach_caller(plan, room, caller)

    binding = Map.fetch!(reception.tools, "transfer").transfer
    context = transfer_context(plan, room, caller, reception, "selected-transfer")

    assert {:error, :rejected} =
             Request.new(binding, %{"destination" => "billing"}, context)

    assert {:error, :rejected} =
             Request.new(
               binding,
               %{"destination" => "billing", "reason" => "   "},
               context
             )

    assert {:error, :rejected} =
             Request.new(
               binding,
               %{"destination" => "billing", "reason" => String.duplicate("x", 1_025)},
               context
             )

    reason = "The caller needs help understanding invoice 17."

    assert {:ok, request} =
             Request.new(
               binding,
               %{"destination" => "billing", "reason" => "  #{reason}  "},
               context
             )

    assert request.reason == reason
    refute inspect(request) =~ reason
  end

  test "a transfer from a legacy selected plan supplies only destination-readable variables" do
    plan = legacy_selected_plan(selected_variables: true)

    caller = Map.fetch!(plan.participants, "caller")

    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call(plan)
    attach_caller(plan, room, caller)

    assert :ok =
             CallEngine.TestTransferConnection.send_text(
               send_command(plan, room, caller, "My private reception note must not transfer.")
             )

    assert_receive {:test_agent_runtime_stream, source_provider, _source_request}

    reason = "The caller needs help understanding invoice 17."

    assert {:ok, transfer_call} =
             ToolCall.new(
               id: "selected-context-transfer",
               name: "transfer",
               arguments: %{"destination" => "billing", "reason" => reason}
             )

    assert {:ok, response} = ModelResponse.new(text: "", tool_calls: [transfer_call])
    send(source_provider, {:test_agent_runtime_response, {:ok, response}})

    assert_receive {:vxpipe_event, %ToolCallCompleted{tool_call_id: "selected-context-transfer"}},
                   2_000

    current = send_command(plan, room, caller, "Can you help with this invoice?")
    assert :ok = CallEngine.TestTransferConnection.send_text(current)

    {_destination_provider, destination_request} =
      receive_request_for_prompt(
        "Handle billing requests.",
        plan.agent_protocol,
        Map.fetch!(plan.participants, "billing").participant_id
      )

    assert Enum.map(destination_request.messages, &{&1.role, &1.content}) == [
             {:system, system_prompt(plan, "billing")},
             {:user,
              JSON.encode!(%{
                "type" => "participant_message",
                "participant_id" => caller.participant_id,
                "agent_mode" => "listener",
                "message" => "Can you help with this invoice?"
              })}
           ]

    assert destination_request.model_context == %{
             "call_variables" => %{
               "collection_schemas" => %{},
               "global_revision" => 0,
               "sections" => %{
                 "order" => %{
                   "revision" => 0,
                   "value" => %{"id" => "invoice-17"}
                 }
               }
             }
           }

    refute inspect(destination_request) =~ reason
    refute inspect(destination_request.model_context) =~ "private-reception-value"
  end

  test "room authority rejects a stale source activation before destination startup" do
    plan = compile_plan()
    caller = Map.fetch!(plan.participants, "caller")
    reception = Map.fetch!(plan.participants, "reception")
    billing = Map.fetch!(plan.participants, "billing")

    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan)
    attach_caller(plan, room, caller)

    request = transfer_request(plan, room, caller, reception, "tool-stale-transfer")

    wrong_source = %{request | source_participant_id: billing.participant_id}
    assert {:error, :rejected} = RoomAuthority.transfer(wrong_source)

    stale_request = %{request | source_activation_id: "act_stale"}

    assert {:error, :rejected} = RoomAuthority.transfer(stale_request)
    assert is_pid(AgentActivationSupervisor.whereis_child(reception.activation_id, :session))
    assert AgentActivationSupervisor.whereis_child(billing.activation_id, :session) == nil

    assert {:error, %Vxpipe.CallEngine.Error{code: :participant_not_found}} =
             CallEngine.participant_snapshot(plan.tenant_id, plan.room_id, billing.participant_id)
  end

  test "failed destination preparation leaves the source responsible" do
    plan = compile_plan(billing_model: "test:unavailable")
    caller = Map.fetch!(plan.participants, "caller")
    reception = Map.fetch!(plan.participants, "reception")
    billing = Map.fetch!(plan.participants, "billing")

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call(plan, archive: archive_options())

    attach_caller(plan, room, caller)

    first = send_command(plan, room, caller, "Please try billing.")
    assert :ok = CallEngine.TestTransferConnection.send_text(first)
    assert_receive {:test_agent_runtime_stream, source_provider, _source_request}

    assert {:ok, transfer_call} =
             ToolCall.new(
               id: "failed-transfer-to-billing",
               name: "transfer",
               arguments: %{"destination" => "billing"}
             )

    assert {:ok, response} = ModelResponse.new(text: "", tool_calls: [transfer_call])
    send(source_provider, {:test_agent_runtime_response, {:ok, response}})

    assert_receive {:vxpipe_event,
                    %ToolCallFailed{
                      tool_call_id: "failed-transfer-to-billing",
                      name: "transfer",
                      reason: :tool_failed
                    }},
                   2_000

    assert_archived_transfer(
      :participant_transfer_started,
      reception,
      caller,
      billing,
      "failed-transfer-to-billing",
      %{}
    )

    assert_archived_transfer(
      :participant_transfer_failed,
      reception,
      caller,
      billing,
      "failed-transfer-to-billing",
      %{
        "cause" => "destination_plan_unavailable",
        "outcome" => "failed",
        "restoration" => "completed"
      }
    )

    reply_to_next_request("The transfer could not be completed.")

    assert_receive {:vxpipe_event, %TextOutput{text: "The transfer could not be completed."}},
                   2_000

    assert_receive {:vxpipe_event, %AgentTurnCompleted{}}, 2_000

    assert is_pid(AgentActivationSupervisor.whereis_child(reception.activation_id, :session))
    assert AgentActivationSupervisor.whereis_child(billing.activation_id, :session) == nil

    assert {:error, %Vxpipe.CallEngine.Error{code: :participant_not_found}} =
             CallEngine.participant_snapshot(plan.tenant_id, plan.room_id, billing.participant_id)

    next = send_command(plan, room, caller, "Are you still there?")
    assert :ok = CallEngine.TestTransferConnection.send_text(next)

    assert_receive {:test_agent_runtime_stream, next_provider, next_request}, 2_000

    assert [%Message{role: :system, content: instructions} | _history] =
             next_request.messages

    assert instructions == system_prompt(plan, "reception")

    assert JSON.decode!(List.last(next_request.messages).content)["message"] ==
             "Are you still there?"

    assert {:ok, next_response} = ModelResponse.new(text: TestDialogue.speaker("Yes."))
    send(next_provider, {:test_agent_runtime_response, {:ok, next_response}})
  end

  test "a total attempt deadline rejects blocked preparation and preserves the source" do
    plan =
      compile_plan(
        billing_model: "test:blocked",
        billing_first_message: %{mode: "fixed", text: "Billing is ready."},
        transfer_timeout_ms: 2_000
      )

    caller = Map.fetch!(plan.participants, "caller")
    reception = Map.fetch!(plan.participants, "reception")
    billing = Map.fetch!(plan.participants, "billing")
    billing_participant_id = billing.participant_id

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan, archive: archive_options())

    attach_caller(plan, room, caller)

    initial = send_command(plan, room, caller, "Please try billing.")
    assert :ok = CallEngine.TestTransferConnection.send_text(initial)

    assert_receive {:test_agent_runtime_stream, source_provider, _source_request}

    assert {:ok, transfer_call} =
             ToolCall.new(
               id: "timed-transfer-to-billing",
               name: "transfer",
               arguments: %{"destination" => "billing"}
             )

    assert {:ok, response} = ModelResponse.new(text: "", tool_calls: [transfer_call])
    send(source_provider, {:test_agent_runtime_response, {:ok, response}})

    assert_receive {:test_agent_runtime_model_preparing, blocked_preparer}, 2_000

    on_exit(fn ->
      send(blocked_preparer, :release_test_agent_runtime_model)
    end)

    duplicate = transfer_request(plan, room, caller, reception, "duplicate-transfer")
    assert {:error, :rejected} = RoomAuthority.transfer(duplicate)

    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: initial_correlation}},
                   2_000

    assert initial_correlation == initial.correlation_id

    held = send_command(plan, room, caller, "Can you answer something else?")

    assert {:error, %Vxpipe.CallEngine.Error{code: :conversation_held}} =
             CallEngine.TestTransferConnection.send_text(held)

    assert_receive {:vxpipe_event,
                    %ToolCallFailed{
                      tool_call_id: "timed-transfer-to-billing",
                      name: "transfer",
                      reason: :tool_failed
                    }},
                   3_000

    assert_archived_transfer(
      :participant_transfer_started,
      reception,
      caller,
      billing,
      "timed-transfer-to-billing",
      %{}
    )

    assert_archived_transfer(
      :participant_transfer_failed,
      reception,
      caller,
      billing,
      "timed-transfer-to-billing",
      %{
        "cause" => "deadline_elapsed",
        "outcome" => "failed",
        "restoration" => "completed"
      }
    )

    reply_to_next_request("The transfer could not be completed.")

    assert is_pid(AgentActivationSupervisor.whereis_child(reception.activation_id, :session))
    assert AgentActivationSupervisor.whereis_child(billing.activation_id, :session) == nil

    assert {:error, %Vxpipe.CallEngine.Error{code: :participant_not_found}} =
             CallEngine.participant_snapshot(plan.tenant_id, plan.room_id, billing.participant_id)

    send(blocked_preparer, :release_test_agent_runtime_model)

    refute_receive {:vxpipe_event, %ToolCallCompleted{tool_call_id: "timed-transfer-to-billing"}},
                   100

    refute_receive {:vxpipe_event,
                    %TextOutput{
                      participant_id: ^billing_participant_id,
                      text: "Billing is ready."
                    }},
                   100

    assert :ok =
             CallEngine.TestTransferConnection.send_text(
               send_command(plan, room, caller, "Are you still there?")
             )

    assert_receive {:test_agent_runtime_stream, next_provider, next_request}, 2_000

    assert [%Message{role: :system, content: instructions} | _history] =
             next_request.messages

    assert instructions == system_prompt(plan, "reception")

    refute Enum.any?(next_request.messages, &(&1.content == held.content))

    assert {:ok, next_response} = ModelResponse.new(text: TestDialogue.speaker("Yes."))
    send(next_provider, {:test_agent_runtime_response, {:ok, next_response}})
  end

  test "a destination that exits after preparation cannot commit the transfer" do
    plan =
      compile_plan(
        billing_model: "test:blocked",
        transfer_timeout_ms: 5_000
      )

    caller = Map.fetch!(plan.participants, "caller")
    reception = Map.fetch!(plan.participants, "reception")
    billing = Map.fetch!(plan.participants, "billing")

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call(plan, archive: archive_options())

    attach_caller(plan, room, caller)

    assert :ok =
             CallEngine.TestTransferConnection.send_text(
               send_command(plan, room, caller, "Please try billing.")
             )

    assert_receive {:test_agent_runtime_stream, source_provider, _source_request}, 2_000

    assert {:ok, transfer_call} =
             ToolCall.new(
               id: "destination-exited-before-commit",
               name: "transfer",
               arguments: %{"destination" => "billing"}
             )

    assert {:ok, response} = ModelResponse.new(text: "", tool_calls: [transfer_call])
    send(source_provider, {:test_agent_runtime_response, {:ok, response}})

    assert_receive {:test_agent_runtime_model_preparing, blocked_preparer}, 2_000

    authority = room_authority(plan)
    %{pending_participant_transfer: %{task: preparation_task}} = :sys.get_state(authority)
    preparation_monitor = Process.monitor(preparation_task.pid)

    assert :ok = :sys.suspend(authority)

    on_exit(fn ->
      try do
        _ = :sys.resume(authority)
      catch
        :exit, _reason -> :ok
      end
    end)

    assert {:ok, scope} = Phase.scope(preparation_task.pid)
    assert scope.authority == authority
    worker_monitor = Process.monitor(scope.preparer.pid)
    send(blocked_preparer, :release_test_agent_runtime_model)
    assert_receive {:DOWN, ^worker_monitor, :process, _worker, :normal}, 2_000

    assert {:ok, destination, _snapshot} =
             CallEngine.ParticipantSupervisor.lookup(
               plan.tenant_id,
               plan.room_id,
               billing.participant_id
             )

    destination_supervisor = GenServer.whereis(destination)
    destination_monitor = Process.monitor(destination_supervisor)

    assert :ok = RoomParticipantSupervisor.stop_participant(room.incarnation_id, destination)

    assert_receive {:DOWN, ^destination_monitor, :process, ^destination_supervisor, :shutdown},
                   2_000

    assert :ok = :sys.resume(authority)

    assert_receive {:vxpipe_event,
                    %ToolCallFailed{
                      tool_call_id: "destination-exited-before-commit",
                      name: "transfer",
                      reason: :tool_failed
                    }},
                   2_000

    assert_receive {:DOWN, ^preparation_monitor, :process, _preparation_task, :shutdown}, 2_000

    assert_archived_transfer(
      :participant_transfer_failed,
      reception,
      caller,
      billing,
      "destination-exited-before-commit",
      %{
        "cause" => "destination_media_unavailable",
        "outcome" => "failed",
        "restoration" => "completed"
      }
    )

    refute_receive {:vxpipe_event,
                    %ToolCallCompleted{tool_call_id: "destination-exited-before-commit"}},
                   100

    assert is_pid(AgentActivationSupervisor.whereis_child(reception.activation_id, :session))

    assert {:error, %Vxpipe.CallEngine.Error{code: :participant_not_found}} =
             CallEngine.participant_snapshot(
               plan.tenant_id,
               plan.room_id,
               billing.participant_id
             )

    reply_to_next_request("The transfer could not be completed.")
  end

  for available? <- [true, false] do
    @restoration_credential_available available?
    test "source speech restoration rechecks credentials when available=#{@restoration_credential_available}" do
      configure_text_to_speech()

      binding = {"tenant-transfer", "deepgram", "default"}

      credentials =
        start_supervised!(
          {Agent, fn -> %{binding => %{"api_key" => "source-private-marker"}} end}
        )

      plan =
        compile_plan(
          billing_model: "test:blocked-unavailable",
          text_to_speech: true
        )

      caller = Map.fetch!(plan.participants, "caller")
      reception = Map.fetch!(plan.participants, "reception")
      billing = Map.fetch!(plan.participants, "billing")

      assert {:ok, room} =
               Vxpipe.CallEngine.TestCallStartup.start_call(plan,
                 archive: archive_options(),
                 credential_source:
                   {Vxpipe.CallEngine.TestTenantCredentialSource, {:store, self(), credentials}}
               )

      attach_caller_connection(plan, room, caller)
      assert_receive {:test_tts_transport_started, source_transport, connection}, 2_000
      assert connection.headers == [{"Authorization", "Token source-private-marker"}]

      TestTextToSpeechTransport.deliver_control(
        source_transport,
        ~s({"type":"Connected","request_id":"initial-source-ready"})
      )

      CallEngine.TestCallStartup.await_ready(room.room_id)

      assert :ok =
               CallEngine.TestTransferConnection.send_text(
                 send_command(plan, room, caller, "Please try billing.")
               )

      assert_receive {:test_agent_runtime_stream, source_provider, _source_request}, 2_000

      assert {:ok, transfer_call} =
               ToolCall.new(
                 id: "restore-source-after-failure",
                 name: "transfer",
                 arguments: %{"destination" => "billing"}
               )

      assert {:ok, response} = ModelResponse.new(text: "", tool_calls: [transfer_call])
      send(source_provider, {:test_agent_runtime_response, {:ok, response}})

      assert_receive {:test_agent_runtime_model_preparing, blocked_preparer}, 2_000

      authority = room_authority(plan)
      %{text_to_speech_capability: %{pid: source_capability}} = :sys.get_state(authority)
      source_monitor = Process.monitor(source_capability)

      TestTextToSpeechTransport.disconnect(source_transport, :test_disconnect)
      assert_receive {:DOWN, ^source_monitor, :process, ^source_capability, _reason}, 2_000
      assert %{text_to_speech_capability: nil} = :sys.get_state(authority)

      authority_monitor = Process.monitor(authority)

      if @restoration_credential_available do
        Agent.update(credentials, &Map.put(&1, binding, %{"api_key" => "current-private-marker"}))
      else
        Agent.update(credentials, &Map.delete(&1, binding))
      end

      send(blocked_preparer, :release_test_agent_runtime_model)

      if @restoration_credential_available do
        assert_receive {:test_tts_transport_started, restored_transport, restored_connection},
                       2_000

        assert restored_connection.headers == [{"Authorization", "Token current-private-marker"}]

        refute_receive {:vxpipe_event,
                        %ToolCallFailed{tool_call_id: "restore-source-after-failure"}},
                       50

        TestTextToSpeechTransport.deliver_control(
          restored_transport,
          ~s({"type":"Connected","request_id":"restored-source"})
        )

        assert_receive {:vxpipe_event,
                        %ToolCallFailed{
                          tool_call_id: "restore-source-after-failure",
                          name: "transfer",
                          reason: :tool_failed
                        }},
                       2_000

        assert_archived_transfer(
          :participant_transfer_started,
          reception,
          caller,
          billing,
          "restore-source-after-failure",
          %{}
        )

        assert_archived_transfer(
          :participant_transfer_failed,
          reception,
          caller,
          billing,
          "restore-source-after-failure",
          %{
            "cause" => "destination_plan_unavailable",
            "outcome" => "failed",
            "restoration" => "completed"
          }
        )

        %{text_to_speech_capability: %{pid: restored_capability}} = :sys.get_state(authority)
        state = :sys.get_state(authority)

        participant =
          Map.fetch!(
            state.participant_supervisors,
            state.text_to_speech_capability.participant_id
          )

        Vxpipe.CallEngine.SpeechOwnership.assert_owned(
          participant,
          Vxpipe.CallEngine.Capability.TextToSpeech.Tree.parent(restored_capability)
        )

        restored_monitor = Process.monitor(restored_capability)
        TestTextToSpeechTransport.disconnect(restored_transport, :test_disconnect)

        assert_receive {:DOWN, ^restored_monitor, :process, ^restored_capability, _reason}, 2_000
        assert %{text_to_speech_capability: nil} = :sys.get_state(authority)
        refute_receive {:test_tts_transport_started, _third_transport, _connection}, 100
      else
        assert_receive {:DOWN, ^authority_monitor, :process, ^authority,
                        :handoff_recovery_failed},
                       2_000

        refute_receive {:test_tts_transport_started, _, _}

        assert_archived_transfer(
          :participant_transfer_failed,
          reception,
          caller,
          billing,
          "restore-source-after-failure",
          %{
            "cause" => "destination_plan_unavailable",
            "outcome" => "failed",
            "restoration" => "failed"
          }
        )
      end
    end
  end

  test "source restoration stays asynchronous and closes the room when required speech times out" do
    start_counter = :atomics.new(1, [])

    configure_text_to_speech(
      start_counter: start_counter,
      block_after_starts: 1
    )

    plan =
      compile_plan(
        billing_model: "test:blocked-unavailable",
        text_to_speech: true,
        transfer_timeout_ms: 1_000
      )

    caller = Map.fetch!(plan.participants, "caller")
    reception = Map.fetch!(plan.participants, "reception")
    billing = Map.fetch!(plan.participants, "billing")

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call(plan, archive: archive_options())

    attach_caller_connection(plan, room, caller)
    assert_receive {:test_tts_transport_started, source_transport, _connection}, 2_000

    TestTextToSpeechTransport.deliver_control(
      source_transport,
      ~s({"type":"Connected","request_id":"initial-source-ready"})
    )

    CallEngine.TestCallStartup.await_ready(room.room_id)

    assert :ok =
             CallEngine.TestTransferConnection.send_text(
               send_command(plan, room, caller, "Please try billing.")
             )

    assert_receive {:test_agent_runtime_stream, source_provider, _source_request}, 2_000

    assert {:ok, transfer_call} =
             ToolCall.new(
               id: "timed-source-restoration",
               name: "transfer",
               arguments: %{"destination" => "billing"}
             )

    assert {:ok, response} = ModelResponse.new(text: "", tool_calls: [transfer_call])
    send(source_provider, {:test_agent_runtime_response, {:ok, response}})

    assert_receive {:test_agent_runtime_model_preparing, blocked_preparer}, 2_000

    authority = room_authority(plan)
    %{text_to_speech_capability: %{pid: source_capability}} = :sys.get_state(authority)
    source_monitor = Process.monitor(source_capability)
    TestTextToSpeechTransport.disconnect(source_transport, :test_disconnect)
    assert_receive {:DOWN, ^source_monitor, :process, ^source_capability, _reason}, 2_000

    send(blocked_preparer, :release_test_agent_runtime_model)

    assert_receive {:test_tts_transport_start_blocked, blocked_transport, _connection}, 2_000

    on_exit(fn ->
      send(blocked_transport, :release_test_tts_transport_start)
    end)

    authority_monitor = Process.monitor(authority)
    snapshot = Task.async(fn -> RoomAuthority.snapshot(plan.tenant_id, plan.room_id) end)
    assert {:ok, _snapshot} = Task.yield(snapshot, 250)

    assert_receive {:DOWN, ^authority_monitor, :process, ^authority, :handoff_recovery_failed},
                   2_000

    assert_archived_transfer(
      :participant_transfer_failed,
      reception,
      caller,
      billing,
      "timed-source-restoration",
      %{
        "cause" => "destination_plan_unavailable",
        "outcome" => "failed",
        "restoration" => "timed_out"
      }
    )

    blocked_monitor = Process.monitor(blocked_transport)
    assert_receive {:DOWN, ^blocked_monitor, :process, ^blocked_transport, _reason}, 2_000

    refute_receive {:test_tts_transport_started, _transport, _connection}, 100
  end

  test "agent re-entry keeps identity and starts a fresh conversation without replaying its greeting" do
    plan =
      compile_plan(
        billing_first_message: %{mode: "fixed", text: "Billing is ready."},
        billing_transfers: ["reception"]
      )

    plan =
      put_in(plan.participants["reception"].transfer_history, %TransferHistory{
        mode: :last_n_spoken,
        turns: 1
      })

    caller = Map.fetch!(plan.participants, "caller")
    reception = Map.fetch!(plan.participants, "reception")
    billing = Map.fetch!(plan.participants, "billing")
    billing_participant_id = billing.participant_id

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call(plan, archive: archive_options())

    attach_caller(plan, room, caller)

    transfer_through_model(
      plan,
      room,
      caller,
      "Please transfer me to billing.",
      "reception",
      "billing",
      "transfer-to-billing"
    )

    _ = RoomAuthority.snapshot(plan.tenant_id, plan.room_id)

    assert_receive {:vxpipe_event,
                    %TextOutput{
                      participant_id: ^billing_participant_id,
                      text: "Billing is ready."
                    }},
                   2_000

    transfer_through_model(
      plan,
      room,
      caller,
      "Please send me back to reception.",
      "billing",
      "reception",
      "transfer-to-reception"
    )

    _ = RoomAuthority.snapshot(plan.tenant_id, plan.room_id)

    assert {:ok, reception_snapshot} =
             CallEngine.participant_snapshot(
               plan.tenant_id,
               plan.room_id,
               reception.participant_id
             )

    assert reception_snapshot.participant_id == reception.participant_id
    assert AgentActivationSupervisor.whereis_child(reception.activation_id, :session) == nil

    reentry_activation_id = active_activation_id(plan, reception.participant_id)
    refute reentry_activation_id == reception.activation_id
    assert is_pid(AgentActivationSupervisor.whereis_child(reentry_activation_id, :session))
    assert_archive_join(reception.participant_id, reentry_activation_id)

    current = send_command(plan, room, caller, "Can reception continue helping me?")
    assert :ok = CallEngine.TestTransferConnection.send_text(current)

    {provider, request} =
      receive_request_for_prompt(reception.prompt, plan.agent_protocol, reception.participant_id)

    assert Enum.map(request.messages, &{&1.role, &1.content}) == [
             {:system, system_prompt(plan, "reception")},
             {:user,
              JSON.encode!(%{
                "type" => "participant_message",
                "participant_id" => caller.participant_id,
                "agent_mode" => "listener",
                "message" => "Can reception continue helping me?"
              })}
           ]

    assert {:ok, transfer_call} =
             ToolCall.new(
               id: "reentered-reception-transfer",
               name: "transfer",
               arguments: %{"destination" => "billing"}
             )

    assert {:ok, response} = ModelResponse.new(text: "", tool_calls: [transfer_call])
    source_monitor = monitor_active_participant(plan, reception.participant_id)
    send(provider, {:test_agent_runtime_response, {:ok, response}})

    assert_receive {:vxpipe_event,
                    %ToolCallCompleted{
                      tool_call_id: "reentered-reception-transfer",
                      result: %{"destination" => "billing", "status" => "completed"}
                    }},
                   2_000

    assert_receive {:DOWN, ^source_monitor, :process, _source_supervisor, _reason}, 2_000
    _ = RoomAuthority.snapshot(plan.tenant_id, plan.room_id)

    refute_receive {:vxpipe_event,
                    %TextOutput{
                      participant_id: ^billing_participant_id,
                      text: "Billing is ready."
                    }},
                   100
  end

  test "transfer retires a source tool-result retry and the destination takes the next turn" do
    plan = compile_plan(selected_variables: true)
    caller = Map.fetch!(plan.participants, "caller")
    source = Map.fetch!(plan.participants, "reception")
    assert {:ok, room} = CallEngine.TestCallStartup.start_call(plan)
    attach_caller(plan, room, caller)

    assert :ok =
             CallEngine.TestTransferConnection.send_text(
               send_command(plan, room, caller, "Check my request.")
             )

    assert_receive {:test_agent_runtime_stream, first, _request}
    {:ok, read} = ToolCall.new(id: "read-before-transfer", name: "read_variables", arguments: %{})
    {:ok, response} = ModelResponse.new(text: "", tool_calls: [read])
    send(first, {:test_agent_runtime_response, {:ok, response}})
    assert_receive {:test_agent_runtime_stream, followup, request}
    assert List.last(request.messages).content =~ "read-before-transfer"
    send(followup, {:test_agent_runtime_response, {:error, :provider_unavailable}})
    assert_receive {:test_agent_runtime_stream, retry, _}, 1_000
    monitor = Process.monitor(retry)

    {:ok, transfer} =
      CallEngine.Tool.InvocationBinding.from_participant_transfer(
        Map.fetch!(source.tools, "transfer")
      )

    assert {:accepted, :blocking} =
             CallEngine.Tool.InvocationRegistry.submit(
               request.correlation.invocation_registry,
               transfer,
               %{"destination" => "billing"},
               request.correlation.tool_context,
               "transfer-during-retry"
             )

    assert_receive {:vxpipe_event, %ToolCallCompleted{tool_call_id: "transfer-during-retry"}},
                   2_000

    assert_receive {:DOWN, ^monitor, :process, ^retry, _}, 2_000

    assert :ok =
             CallEngine.TestTransferConnection.send_text(
               send_command(plan, room, caller, "Florida")
             )

    assert_receive {:test_agent_runtime_stream, destination, request}
    assert hd(request.messages).content == system_prompt(plan, "billing")
    assert JSON.decode!(List.last(request.messages).content)["message"] == "Florida"
    {:ok, response} = ModelResponse.new(text: TestDialogue.speaker("Billing has your location."))
    send(destination, {:test_agent_runtime_response, {:ok, response}})
    assert_receive {:vxpipe_event, %TextOutput{text: "Billing has your location."}}
  end

  test "a configured transfer retires quiet before its held caller can receive expiry" do
    plan =
      compile_plan(
        billing_model: "test:blocked-unavailable",
        reception_tools: %{"idle" => %{type: "platform", tool: "idle"}}
      )

    {:ok, protocol} = CallEngine.AgentProtocol.capture()
    {:ok, plan} = CallEngine.AgentProtocol.pin(plan, protocol)
    caller = Map.fetch!(plan.participants, "caller")
    source = Map.fetch!(plan.participants, "reception")
    assert {:ok, room} = CallEngine.TestCallStartup.start_call_raw(plan)
    attach_caller(plan, room, caller)
    await_idle = CallEngine.TestVoiceToolRoom.watch_idle_admission(plan, "reception")
    command = send_command(plan, room, caller, "Wait while transfer is prepared")
    assert :ok = CallEngine.TestTransferConnection.send_text(command)
    assert_receive {:test_agent_runtime_stream, model, _request}

    {:ok, idle} =
      ToolCall.new(
        id: "idle-before-transfer",
        name: "idle",
        arguments: %{"duration_seconds" => 1}
      )

    {:ok, response} = ModelResponse.new(text: "", tool_calls: [idle])
    send(model, {:test_agent_runtime_response, {:ok, response}})
    correlation = command.correlation_id
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^correlation}}
    authority = room_authority(plan)
    await_idle.()
    before_transfer = :sys.get_state(authority)
    assert before_transfer.idle_wait.phase == :quiet
    token = before_transfer.idle_wait.token
    transfer = transfer_request(plan, room, caller, source, "transfer-during-idle")
    task = Task.async(fn -> RoomAuthority.transfer(transfer) end)
    assert_receive {:test_agent_runtime_model_preparing, blocked_preparer}, 2_000
    on_exit(fn -> send(blocked_preparer, :release_test_agent_runtime_model) end)
    held = :sys.get_state(authority)
    assert MapSet.member?(held.held_participant_ids, caller.participant_id)
    assert held.idle_wait == nil
    send(authority, {:vxpipe_idle_wait_deadline, token, :quiet})

    assert_receive {:vxpipe_event,
                    %ToolCallCompleted{
                      tool_call_id: "idle-before-transfer",
                      result: %{"status" => "cancelled", "reason" => "source_replaced"}
                    }},
                   1_000

    refute_receive {:test_agent_runtime_stream, _, _}, 1_100
    send(blocked_preparer, :release_test_agent_runtime_model)
    assert Task.await(task, 3_000) == {:error, :unavailable}
    assert :sys.get_state(authority).held_participant_ids == MapSet.new()

    assert :ok =
             CallEngine.TestTransferConnection.send_text(
               send_command(plan, room, caller, "Continue here")
             )

    assert_receive {:test_agent_runtime_stream, resumed, request}
    assert JSON.decode!(List.last(request.messages).content)["message"] == "Continue here"

    assert Enum.count(
             request.messages,
             &(&1.origin == :engine and &1.content =~ ~s("status":"cancelled"))
           ) == 1

    refute Enum.any?(request.messages, &(&1.content =~ ~s("event":"idle_timeout")))
    Vxpipe.CallEngine.TestVoiceToolRoom.reply(resumed, :listener, nil)
  end

  defp legacy_selected_plan(options \\ []) do
    plan = compile_plan(options)

    plan =
      put_in(plan.participants["billing"].transfer_history, %TransferHistory{
        mode: :selected,
        turns: nil
      })

    put_in(
      plan.participants["reception"].tools["transfer"].transfer.targets["billing"].reason_required,
      true
    )
  end

  defp compile_plan(options \\ []) do
    billing_mode = Keyword.get(options, :billing_mode, :llm)
    billing_model = Keyword.get(options, :billing_model, "test:scripted")

    billing_first_message =
      Keyword.get(options, :billing_first_message, %{mode: "wait_for_input"})

    billing_transfers = Keyword.get(options, :billing_transfers, [])

    reception_transfer_history =
      Keyword.get(options, :reception_transfer_history, %{mode: "fresh"})

    transfer_timeout_ms = Keyword.get(options, :transfer_timeout_ms, 30_000)
    transfer_history = Keyword.get(options, :transfer_history, %{mode: "fresh"})
    text_to_speech? = Keyword.get(options, :text_to_speech, false)

    {first_message, capabilities} =
      case billing_mode do
        :llm ->
          {billing_first_message, agent_capabilities(billing_model, text_to_speech?)}

        :speech_to_speech ->
          {%{mode: "fixed", text: "HI"},
           %{speech_to_speech: %{provider: "morse", model: "morse-duplex"}}}
      end

    {call_variables, initial_variables, reception_permissions, billing_permissions} =
      variable_setup(options)

    assert {:ok, flow} =
             FlowDefinition.new(
               %{
                 schema_version: FlowDefinition.schema_version(),
                 incoming_call: %{caller: "caller", handled_by: "reception"},
                 defaults: %{
                   model_type: "llm",
                   capabilities: %{
                     speech_to_text: %{provider: "morse", model: "morse"},
                     text_to_speech: %{provider: "morse", model: "morse"}
                   }
                 },
                 call_variables: call_variables,
                 transfer_policy: %{attempt_timeout_ms: transfer_timeout_ms},
                 participants: %{
                   "caller" => %{
                     type: "human",
                     connection: %{
                       service: "web",
                       mode: "receive",
                       admission: "start_call"
                     }
                   },
                   "reception" => %{
                     type: "agent",
                     prompt: "Route callers safely.",
                     transfer_history: reception_transfer_history,
                     first_message: %{mode: "wait_for_input"},
                     capabilities: agent_capabilities("test:scripted", text_to_speech?),
                     tools: Keyword.get(options, :reception_tools, %{}),
                     keypad_actions:
                       if(Keyword.get(options, :keypad),
                         do: %{
                           "caller" => %{
                             "1" => %{
                               type: "variable",
                               section: "order",
                               path: ["callback", "requested"]
                             },
                             "6" => %{type: "transfer", participant: "billing"}
                           }
                         },
                         else: %{}
                       ),
                     variable_permissions: reception_permissions,
                     transfers: ["billing"]
                   },
                   "billing" => %{
                     type: "agent",
                     description: "A billing specialist",
                     prompt: "Handle billing requests.",
                     transfer_history: transfer_history,
                     first_message: first_message,
                     model_type: Atom.to_string(billing_mode),
                     capabilities: capabilities,
                     tools: %{},
                     variable_permissions: billing_permissions,
                     transfers: billing_transfers
                   }
                 },
                 limits: %{max_duration_ms: 60_000}
               },
               resource_id: "transfer-flow",
               revision: 1
             )

    assert {:ok, invocation} =
             CallInvocation.new(
               %{
                 flow: %{id: "transfer-flow", revision: 1},
                 initial_variables: initial_variables,
                 transport: %{type: "web"}
               },
               tenant_id: "tenant-transfer",
               actor_id: "actor-transfer",
               call_id: unique_id("call"),
               room_id: unique_id("room")
             )

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(flow, invocation, %{
               host_tools: %{}
             })

    plan
  end

  defp agent_capabilities(model, true) do
    %{
      model_inference: %{provider: "fixture", model: model},
      text_to_speech: %{
        provider: "deepgram",
        model: "flux-test-voice",
        options: %{encoding: "linear16", sample_rate: 48_000}
      }
    }
  end

  defp agent_capabilities(model, false),
    do: %{model_inference: %{provider: "fixture", model: model}}

  defp configure_text_to_speech(transport_options \\ []) do
    settings = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    text_to_speech = [
      providers: %{
        Vxpipe.Providers.Deepgram.TTSSession => [
          enabled: true,
          wire_module: TestTextToSpeechTransport,
          wire_options: Keyword.merge([observer: self()], transport_options),
          maximum_requests: 2
        ]
      }
    ]

    Application.put_env(
      :vxpipe_call_engine,
      Vxpipe.CallEngine.Application,
      Keyword.put(settings, :text_to_speech, text_to_speech)
    )
  end

  defp complete_spoken_response(voice, sink, speech_id, correlation) do
    assert_receive {:test_tts_control, ^voice, _flush}

    TestTextToSpeechTransport.deliver_control(
      voice,
      JSON.encode!(%{"type" => "SpeechStarted", "speech_id" => speech_id})
    )

    TestTextToSpeechTransport.deliver_audio(voice, <<1, 0, 2, 0>>)
    assert_receive {:test_audio_output, ^sink, %{correlation_id: ^correlation}}

    TestTextToSpeechTransport.deliver_control(
      voice,
      JSON.encode!(%{"type" => "SpeechMetadata", "speech_id" => speech_id})
    )

    assert_receive {:test_audio_output_finish, ^sink, ^correlation}
    :ok = CallEngine.TestAudioOutputSink.playback_started(sink)
    :ok = CallEngine.TestAudioOutputSink.playback_completed(sink)
  end

  defp variable_setup(options) do
    if Keyword.get(options, :keypad), do: keypad_variables(), else: transfer_variables(options)
  end

  defp keypad_variables do
    schema = %{
      "type" => "object",
      "properties" => %{
        "callback" => %{
          "type" => "object",
          "properties" => %{
            "requested" => %{"type" => "boolean"},
            "label" => %{"type" => "string"}
          }
        }
      },
      "additionalProperties" => false
    }

    {%{sections: %{"order" => %{schema: schema}}},
     %{"order" => %{"callback" => %{"label" => "keep"}}}, %{"order" => ["read", "write"]}, %{}}
  end

  defp transfer_variables(options) do
    if Keyword.get(options, :selected_variables, false) do
      sections = %{
        "order" => %{
          schema: %{
            "type" => "object",
            "properties" => %{"id" => %{"type" => "string"}},
            "additionalProperties" => false
          }
        },
        "reception_private" => %{
          schema: %{
            "type" => "object",
            "properties" => %{"note" => %{"type" => "string"}},
            "additionalProperties" => false
          }
        }
      }

      initial_variables = %{
        "order" => %{"id" => "invoice-17"},
        "reception_private" => %{"note" => "private-reception-value"}
      }

      {
        %{sections: sections},
        initial_variables,
        %{"reception_private" => ["read"]},
        %{"order" => ["read"]}
      }
    else
      {%{sections: %{}}, %{}, %{}, %{}}
    end
  end

  defp attach_caller(plan, room, caller) do
    command = attach_caller_connection(plan, room, caller)
    CallEngine.TestCallStartup.await_ready(room.room_id)
    command
  end

  defp attach_caller_connection(plan, room, caller) do
    assert {:ok, command} =
             AttachConnection.new(
               tenant_id: plan.tenant_id,
               actor_id: plan.actor_id,
               room_id: plan.room_id,
               incarnation_id: room.incarnation_id,
               participant_id: caller.participant_id,
               connection_id: "connection-transfer",
               deadline: future_deadline()
             )

    assert {:ok, _attachment} = CallEngine.TestTransferConnection.attach(command, nil)
    command
  end

  defp keypad_press(command, key, event_id) do
    CallEngine.TestTransferConnection.run(command, fn ->
      CallEngine.keypad_input(
        command.tenant_id,
        command.room_id,
        command.incarnation_id,
        command.participant_id,
        key,
        %{source: :media_stream, event_id: event_id}
      )
    end)
  end

  defp send_command(plan, room, caller, content) do
    assert {:ok, command} =
             SendText.new(
               tenant_id: plan.tenant_id,
               actor_id: plan.actor_id,
               room_id: plan.room_id,
               incarnation_id: room.incarnation_id,
               participant_id: caller.participant_id,
               connection_id: "connection-transfer",
               correlation_id: unique_id("turn"),
               content: content,
               deadline: future_deadline()
             )

    command
  end

  defp transfer_request(plan, room, caller, source, tool_call_id) do
    context = transfer_context(plan, room, caller, source, tool_call_id)

    binding = Map.fetch!(source.tools, "transfer").transfer

    assert {:ok, request} =
             Request.new(binding, %{"destination" => "billing"}, context)

    request
  end

  defp transfer_context(plan, room, caller, source, tool_call_id) do
    %Context{
      tenant_id: plan.tenant_id,
      room_id: plan.room_id,
      incarnation_id: room.incarnation_id,
      agent_participant_id: source.participant_id,
      source_participant_id: caller.participant_id,
      connection_id: "connection-transfer",
      command_id: "command-#{tool_call_id}",
      correlation_id: "turn-#{tool_call_id}",
      agent_request_id: "request-#{tool_call_id}",
      tool_call_id: tool_call_id,
      audio_response: false
    }
  end

  defp system_prompt(plan, key) do
    agent = Map.fetch!(plan.participants, key)
    expected_prompt(agent.prompt, plan.agent_protocol, agent.participant_id)
  end

  defp future_deadline, do: DateTime.add(DateTime.utc_now(), 5, :second)

  defp expected_prompt(prompt, protocol, participant_id) do
    {:ok, instructions} = Protocol.instructions(protocol, prompt, :llm)
    instructions <> "\n\nCurrent agent participant_id: " <> JSON.encode!(participant_id) <> "."
  end

  defp receive_request_for_prompt(prompt, protocol, participant_id) do
    expected = expected_prompt(prompt, protocol, participant_id)

    receive do
      {:test_agent_runtime_stream, provider,
       %{messages: [%Message{role: :system, content: ^expected} | _history]} = request} ->
        {provider, request}

      {:test_agent_runtime_stream, provider, _stale_source_request} ->
        text =
          ~s({"type":"participant_message","participant_id":"agent","agent_mode":"listener","message":null})

        assert {:ok, response} = ModelResponse.new(text: text)
        send(provider, {:test_agent_runtime_response, {:ok, response}})
        receive_request_for_prompt(prompt, protocol, participant_id)
    after
      2_000 -> flunk("timed out waiting for agent prompt #{inspect(prompt)}")
    end
  end

  defp transfer_through_model(
         plan,
         room,
         caller,
         input,
         source_flow_key,
         destination,
         tool_call_id
       ) do
    source = Map.fetch!(plan.participants, source_flow_key)
    source_monitor = monitor_active_participant(plan, source.participant_id)

    assert :ok =
             CallEngine.TestTransferConnection.send_text(send_command(plan, room, caller, input))

    {provider, _request} =
      receive_request_for_prompt(source.prompt, plan.agent_protocol, source.participant_id)

    assert {:ok, transfer_call} =
             ToolCall.new(
               id: tool_call_id,
               name: "transfer",
               arguments: %{"destination" => destination}
             )

    assert {:ok, response} = ModelResponse.new(text: "", tool_calls: [transfer_call])
    send(provider, {:test_agent_runtime_response, {:ok, response}})

    assert_receive {:vxpipe_event,
                    %ToolCallCompleted{
                      tool_call_id: ^tool_call_id,
                      result: %{"destination" => ^destination, "status" => "completed"}
                    }},
                   2_000

    assert_receive {:DOWN, ^source_monitor, :process, _source_supervisor, _reason}, 2_000
  end

  defp monitor_active_participant(plan, participant_id) do
    key = {:participant_supervisor, plan.tenant_id, plan.room_id, participant_id}

    assert [{participant_supervisor, _value}] =
             Registry.lookup(Vxpipe.CallEngine.RoomRegistry, key)

    Process.monitor(participant_supervisor)
  end

  defp room_authority(plan) do
    assert [{authority, _value}] =
             Registry.lookup(
               Vxpipe.CallEngine.RoomRegistry,
               {plan.tenant_id, plan.room_id}
             )

    authority
  end

  defp active_activation_id(plan, participant_id) do
    key = {:participant_supervisor, plan.tenant_id, plan.room_id, participant_id}

    assert [{participant_supervisor, _value}] =
             Registry.lookup(Vxpipe.CallEngine.RoomRegistry, key)

    assert {:agent_activation, activation_supervisor, :supervisor, [AgentActivationSupervisor]} =
             List.keyfind(Supervisor.which_children(participant_supervisor), :agent_activation, 0)

    assert [{:agent_activation, activation_id, :supervisor}] =
             Registry.keys(Vxpipe.CallEngine.RoomRegistry, activation_supervisor)

    activation_id
  end

  defp assert_archive_join(participant_id, activation_id) do
    receive do
      {:test_archive_fact,
       %Fact{
         kind: :participant_joined,
         participant_id: ^participant_id,
         activation_id: ^activation_id
       }} ->
        :ok

      {:test_archive_fact, %Fact{}} ->
        assert_archive_join(participant_id, activation_id)
    after
      2_000 ->
        flunk(
          "timed out waiting for archived participant join #{participant_id} / #{activation_id}"
        )
    end
  end

  defp assert_archived_transfer(
         kind,
         source,
         caller,
         destination,
         tool_call_id,
         additional_payload
       ) do
    receive do
      {:test_archive_fact,
       %Fact{
         kind: ^kind,
         participant_id: source_participant_id,
         activation_id: source_activation_id,
         source_participant_id: caller_participant_id,
         tool_call_id: ^tool_call_id,
         public_sequence: nil,
         payload: payload
       }} ->
        assert source_participant_id == source.participant_id
        assert source_activation_id == source.activation_id
        assert caller_participant_id == caller.participant_id

        assert payload ==
                 Map.merge(
                   %{
                     "destination_flow_key" => destination.flow_key,
                     "destination_participant_id" => destination.participant_id,
                     "trigger" => %{"type" => "model", "tool_call_id" => tool_call_id},
                     "source_flow_key" => source.flow_key
                   },
                   additional_payload
                 )

      {:test_archive_fact, %Fact{}} ->
        assert_archived_transfer(
          kind,
          source,
          caller,
          destination,
          tool_call_id,
          additional_payload
        )
    after
      2_000 -> flunk("timed out waiting for archived #{kind} fact")
    end
  end

  defp archive_options do
    [
      enabled: true,
      writer: {TestCollectingArchiveWriter, self()},
      maximum_pending_facts: 64,
      retry_delay_ms: 5,
      drain_timeout_ms: 1_000
    ]
  end

  defp reply_to_next_request(text) do
    assert_receive {:test_agent_runtime_stream, provider, _request}, 2_000
    assert {:ok, response} = ModelResponse.new(text: TestDialogue.speaker(text))
    send(provider, {:test_agent_runtime_response, {:ok, response}})
  end

  defp unique_id(prefix),
    do: "#{prefix}-#{System.unique_integer([:positive, :monotonic])}"
end
