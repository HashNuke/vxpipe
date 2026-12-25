defmodule Vxpipe.CallEngine.HumanPhoneTransferRoomTest do
  use ExUnit.Case, async: false

  alias Vxpipe.AgentRuntime.{ModelResponse, ToolCall}
  alias Vxpipe.CallEngine

  alias Vxpipe.CallEngine.{
    FlowDefinition,
    CallInvocation,
    ConnectionAttachment,
    FlowDefinitionCompiler,
    TestAudioOutputSink,
    TestTransferConnection,
    TestOutboundLegConnector,
    TestSelectiveAgentRuntimeModelProvider,
    TestTextToSpeechTransport
  }

  alias Vxpipe.CallEngine.Command.{AttachConnection, ParticipantTransferControl, SendText}
  alias Vxpipe.CallEngine.Event.ToolCallCompleted
  alias Vxpipe.CallEngine.Event.ToolCallFailed
  alias Vxpipe.CallEngine.Telephony.{OutboundLegRequest, OutboundLegRequestResolver}

  setup do
    original = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    agent_runtime =
      original
      |> Keyword.fetch!(:agent_runtime)
      |> Keyword.put(:implementation, :agent_runtime)
      |> Keyword.put(:fixture, {TestSelectiveAgentRuntimeModelProvider, [owner: self()]})

    text_to_speech = [
      providers: %{
        Vxpipe.Providers.Deepgram.TTSSession => [
          enabled: true,
          wire_module: TestTextToSpeechTransport,
          wire_options: [observer: self(), ready_on_start: true],
          maximum_requests: 2
        ]
      }
    ]

    Application.put_env(
      :vxpipe_call_engine,
      Vxpipe.CallEngine.Application,
      original
      |> Keyword.put(:agent_runtime, agent_runtime)
      |> Keyword.put(:text_to_speech, text_to_speech)
    )

    on_exit(fn ->
      Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, original)
    end)

    :ok
  end

  test "automatic Entry bridges the staff phone when media is ready without a voice or press 1" do
    {plan, room, _dial, authority} = start_desk(nil)
    bridge_staff(plan, room, authority, plan.participants["desk"])
  end

  test "release after a committed bridge cannot bring the backup into the room" do
    {plan, room, dial, authority} = start_desk("backup")
    bridge_staff(plan, room, authority, plan.participants["desk"])
    send(authority, {:vxpipe_staff_released, dial.entry_attempt, self(), :busy})
    assert :sys.get_state(authority).pending_participant_transfer == nil
    refute_received {:test_outbound_leg_connect, _, _, _}
  end

  test "caller abandonment stops the authority monitored by the ringing leg" do
    {_, _, dial, authority} = start_desk("backup")
    monitor = Process.monitor(dial.room_owner)
    assert :ok = stop_supervised({TestTransferConnection, "caller-connection"})

    assert_receive {:DOWN, ^monitor, :process, ^authority,
                    {:shutdown, {:startup_failure, :caller_disconnected}}},
                   2000

    refute_received {:test_outbound_leg_connect, _, _, _}
  end

  test "an agent backup that misses readiness ends without a third destination" do
    {_, _, dial, authority} = start_desk("agent")
    monitor = Process.monitor(authority)
    send(authority, {:vxpipe_staff_released, dial.entry_attempt, self(), :busy})
    assert_receive {:test_tts_transport_started, _, _}, 2000
    pending = :sys.get_state(authority).pending_participant_transfer
    send(authority, {:vxpipe_participant_transfer_deadline, pending.task.ref})

    assert_receive {:DOWN, ^monitor, :process, ^authority,
                    {:shutdown, {:startup_failure, :entry_start_failed}}},
                   2000

    refute_received {:test_outbound_leg_connect, _, _, _}
  end

  test "a local timeout waits for release and the second failure ends the room" do
    {_, _, dial, authority} = start_desk("backup")
    monitor = Process.monitor(authority)
    pending = :sys.get_state(authority).pending_participant_transfer
    send(authority, {:vxpipe_participant_transfer_deadline, pending.task.ref})
    assert_receive {:test_outbound_leg_disconnect, _, _}, 2000
    send(authority, {:vxpipe_staff_released, dial.entry_attempt, authority, :busy})
    assert is_nil(:sys.get_state(authority).pending_participant_transfer)
    refute_received {:test_outbound_leg_connect, _, _, _}
    send(authority, {:vxpipe_staff_released, dial.entry_attempt, self(), :no_answer})
    assert_receive {:test_outbound_leg_connect, _, backup, _}, 2000
    send(authority, {:entry_cleanup_elapsed, dial.entry_attempt})
    send(authority, {:vxpipe_staff_released, backup.entry_attempt, self(), :failed})

    assert_receive {:DOWN, ^monitor, :process, ^authority,
                    {:shutdown, {:startup_failure, :entry_start_failed}}},
                   2000

    refute_received {:test_outbound_leg_connect, _, _, _}
  end

  test "a late release cannot dial after cleanup expires" do
    {_, _, dial, authority} = start_desk("backup")
    monitor = Process.monitor(authority)
    pending = :sys.get_state(authority).pending_participant_transfer
    send(authority, {:vxpipe_participant_transfer_deadline, pending.task.ref})
    assert_receive {:test_outbound_leg_disconnect, _, _}, 2000
    send(authority, {:entry_cleanup_elapsed, dial.entry_attempt})
    send(authority, {:vxpipe_staff_released, dial.entry_attempt, self(), :no_answer})

    assert_receive {:DOWN, ^monitor, :process, ^authority,
                    {:shutdown, {:startup_failure, :entry_start_failed}}},
                   2000

    refute_received {:test_outbound_leg_connect, _, _, _}
  end

  test "an agent backup only starts on failure and receives the original caller" do
    {plan, _, dial, authority} = start_desk("agent")
    refute_received {:test_tts_transport_started, _, _}
    send(authority, {:vxpipe_staff_released, dial.entry_attempt, self(), :busy})
    assert_receive {:test_tts_transport_started, voice, _}, 2000

    TestTextToSpeechTransport.deliver_control(
      voice,
      ~s({"type":"Connected","request_id":"backup-ready"})
    )

    CallEngine.TestCallStartup.await_ready(plan.room_id)
    state = :sys.get_state(authority)
    assert MapSet.member?(state.participant_ids, plan.participants["agent"].participant_id)
    assert MapSet.member?(state.participant_ids, plan.participants["caller"].participant_id)
    refute_received {:test_outbound_leg_connect, _, _, _}
  end

  for result <- [:not_submitted, :failed, :caller_id_rejected] do
    @result result
    test "a synchronous #{@result} result can retry only with proof that no dial started" do
      context = %{observer: self(), owner: self(), block?: true, result: @result}
      {_, _, _, authority} = start_desk("backup", context)
      monitor = Process.monitor(authority)
      assert_receive {:blocked_dial, worker}
      send(worker, :release_test_dial)

      if @result == :not_submitted do
        assert_receive {:test_outbound_leg_connect, second, %{to: "+15550001002"}, _}, 2000
        send(second, :release_test_dial)
      end

      assert_receive {:DOWN, ^monitor, :process, ^authority,
                      {:shutdown, {:startup_failure, :entry_start_failed}}},
                     2000

      refute_received {:test_outbound_leg_connect, _, _, _}
    end
  end

  for status <- [:accepted, :unknown] do
    @submission status
    test "early release waits for the exact owner of a #{status} submission" do
      context = %{
        observer: self(),
        owner: self(),
        block?: true,
        hold_cleanup: true,
        submission_status: @submission
      }

      {_, _, dial, authority} = start_desk("backup", context)
      monitor = Process.monitor(authority)
      send(authority, {:vxpipe_staff_released, dial.entry_attempt, self(), :busy})
      send(authority, {:vxpipe_staff_released, dial.entry_attempt, authority, :failed})

      assert :sys.get_state(authority).pending_participant_transfer.request.destination_flow_key ==
               "desk"

      refute_received {:test_outbound_leg_connect, _, _, _}
      assert_receive {:blocked_dial, worker}
      send(worker, :release_test_dial)

      if @submission == :accepted do
        assert_receive {:test_outbound_leg_disconnect, cleanup, _}, 2000
        refute_received {:test_outbound_leg_connect, _, _, _}
        send(cleanup, :finish_cleanup)
        assert_receive {:test_outbound_leg_connect, _, %{to: "+15550001002"}, _}, 2000
      else
        assert_receive {:test_outbound_leg_disconnect, cleanup, _}, 2000
        send(cleanup, :finish_cleanup)

        assert_receive {:DOWN, ^monitor, :process, ^authority,
                        {:shutdown, {:startup_failure, :entry_start_failed}}},
                       2000

        refute_received {:test_outbound_leg_connect, _, _, _}
      end
    end
  end

  for {reason, cause} <- [
        rejected: "staff_rejected",
        no_answer: "staff_unanswered",
        connection_failed: "staff_connection_failed",
        failed: "destination_connection_unavailable",
        hangup: "destination_connection_unavailable"
      ] do
    test "confirmed #{reason} is recorded before the single backup" do
      {_, _, dial, authority} = start_desk("backup")
      send(authority, {:vxpipe_staff_released, dial.entry_attempt, self(), unquote(reason)})

      # The writer and dialer run independently. The room sequences both facts
      # before dispatching the backup dial.
      assert_receive {:test_archive_fact,
                      %{
                        kind: :participant_transfer_failed,
                        sequence: failure_sequence,
                        payload: %{"destination_flow_key" => "desk", "cause" => unquote(cause)}
                      }},
                     1500

      assert_receive {:test_archive_fact,
                      %{
                        kind: :participant_transfer_started,
                        sequence: backup_sequence,
                        payload: %{
                          "destination_flow_key" => "backup",
                          "trigger" => %{"reason" => "primary_failed"}
                        }
                      }},
                     1500

      assert failure_sequence < backup_sequence
      assert_receive {:test_outbound_leg_connect, _, backup, _}, 2000
      assert backup.to == "+15550001002"
      refute_received {:test_outbound_leg_connect, _, _, _}
    end
  end

  test "only confirmed release of the current primary can ring one backup" do
    {plan, room, dial, authority} = start_desk("backup")
    token = dial.entry_attempt
    assert is_reference(token)
    send(authority, {:vxpipe_staff_released, make_ref(), self(), :busy})

    assert :sys.get_state(authority).pending_participant_transfer.request.destination_flow_key ==
             "desk"

    send(authority, {:vxpipe_staff_released, token, self(), :busy})
    assert_receive {:test_outbound_leg_disconnect, _, _}, 2000

    assert_receive {:test_outbound_leg_connect, _,
                    %OutboundLegRequest{to: "+15550001002", ring_timeout_ms: 15_000} = backup, _},
                   2000

    assert backup.call_id == plan.call_id

    assert_receive {:test_archive_fact,
                    %{
                      kind: :participant_transfer_failed,
                      payload: %{"cause" => "staff_busy", "destination_flow_key" => "desk"}
                    }},
                   1000

    assert_receive {:test_archive_fact,
                    %{
                      kind: :participant_transfer_started,
                      payload: %{
                        "trigger" => %{"reason" => "primary_failed"},
                        "destination_flow_key" => "backup"
                      }
                    }},
                   1000

    assert backup.incarnation_id == room.incarnation_id
    send(authority, {:vxpipe_staff_released, token, self(), :busy})
    await_transfer_preparation(authority, System.monotonic_time(:millisecond) + 2000)

    assert :sys.get_state(authority).pending_participant_transfer.request.destination_flow_key ==
             "backup"

    refute_received {:test_outbound_leg_connect, _, _, _}
    bridge_staff(plan, room, authority, plan.participants["backup"])
  end

  defp start_desk(backup, context \\ self()) do
    source = %{
      schema_version: FlowDefinition.schema_version(),
      wait_sounds: %{call_setup: nil},
      incoming_call: %{caller: "caller", handled_by: "desk", phone_handler: %{}},
      defaults: %{model_type: "llm", capabilities: %{}},
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "desk" => %{
          type: "human",
          connection: %{
            service: "primary-phone",
            mode: "dial",
            number: "+15550001001",
            caller_id: %{type: "number", number: "+15550001201"}
          }
        }
      }
    }

    source =
      if backup do
        second =
          source.participants["desk"]
          |> put_in([:connection, :number], "+15550001002")
          |> put_in([:connection, :ring_timeout_ms], 15_000)

        source
        |> put_in([:participants, backup], second)
        |> put_in([:incoming_call, :phone_handler], %{fallback: backup})
      else
        source
      end

    source =
      if backup == "agent" do
        source
        |> put_in([:participants, backup], %{
          type: "agent",
          prompt: "Help the caller.",
          capabilities: %{
            model_inference: %{provider: "fixture", model: "test:scripted"},
            text_to_speech: %{
              provider: "deepgram",
              model: "flux-test-voice",
              options: %{encoding: "linear16", sample_rate: 48_000}
            }
          }
        })
        |> put_in([:defaults, :capabilities, :speech_to_text], %{
          provider: "morse",
          model: "morse"
        })
      else
        source
      end

    assert {:ok, flow} = FlowDefinition.new(source, resource_id: "direct", revision: 1)

    assert {:ok, invocation} =
             CallInvocation.new(%{flow: %{id: "direct", revision: 1}, transport: %{type: "web"}},
               tenant_id: "tenant",
               actor_id: "actor",
               call_id: unique_id("call"),
               room_id: unique_id("room")
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})

    assert {:ok, room} =
             CallEngine.TestCallStartup.start_call(plan,
               archive: [
                 enabled: true,
                 writer: {CallEngine.TestCollectingArchiveWriter, self()},
                 maximum_pending_facts: 64,
                 retry_delay_ms: 5,
                 drain_timeout_ms: 1000
               ],
               outbound_leg_connector: {TestOutboundLegConnector, context}
             )

    caller_sink = start_supervised!({TestAudioOutputSink, observer: self()}, id: :caller)

    assert {:ok, %ConnectionAttachment{admission: :main}} =
             attach(plan, room, plan.participants["caller"], "caller-connection", caller_sink)

    assert_receive {:test_outbound_leg_connect, worker,
                    %OutboundLegRequest{to: "+15550001001"} = dial, _},
                   2000

    assert dial.ring_timeout_ms == 30_000
    assert_receive {:test_audio_output, ^caller_sink, _}, 2000
    authority = room_authority(plan)

    if is_map(context),
      do: send(self(), {:blocked_dial, worker}),
      else: await_transfer_preparation(authority, System.monotonic_time(:millisecond) + 2000)

    assert :sys.get_state(authority).startup.deadline_ms >
             System.monotonic_time(:millisecond) + 30_000

    {plan, room, dial, authority}
  end

  defp bridge_staff(plan, room, authority, staff) do
    staff_sink = start_supervised!({TestAudioOutputSink, observer: self()}, id: :staff)

    assert {:ok,
            %ConnectionAttachment{admission: :transfer_preparation, transfer_attempt_id: attempt}} =
             attach(plan, room, staff, "phone-leg", staff_sink)

    before_media = :sys.get_state(authority)
    refute before_media.startup_ready?
    assert before_media.pending_participant_transfer.attempt_id == attempt

    assert :ok =
             TestTransferConnection.control(
               transfer_control(plan, room, staff, attempt, :media_ready)
             )

    CallEngine.TestCallStartup.await_ready(plan.room_id)
    state = :sys.get_state(authority)
    assert is_nil(state.pending_participant_transfer)
    assert is_nil(state.entry_run)
    refute_received {:test_audio_output, ^staff_sink, _}
    assert MapSet.member?(state.participant_ids, staff.participant_id)
    refute_received {:test_tts_transport_started, _, _}
    refute_received {:test_outbound_leg_connect, _, _, _}
  end

  test "the outbound request preserves the host's exact prepared service reference" do
    plan = compile_plan()
    support = Map.fetch!(plan.participants, "human-support")

    reference = %Vxpipe.CallEngine.Telephony.ServiceReference{
      tenant_id: plan.tenant_id,
      service_id: "10000000-0000-4000-8000-000000000001",
      name: support.connection.service,
      provider: "telnyx",
      provider_connection_id: "connection-1",
      credential_id: "20000000-0000-4000-8000-000000000002"
    }

    support = %{support | telephony_service: reference}

    assert {:ok, %{service_reference: ^reference}} =
             OutboundLegRequestResolver.resolve(plan, support, "rinc-probe")
  end

  @phone_instruction "Please press 1 to connect the call"

  for {label, notice, expected} <- [
        {"rendered", "Contact {{ routing.support_number }}.",
         "The caller pressed 6. Contact +15550001001."},
        {"timeout", "Contact {{ routing.support_number }}.", "Taylor is calling about order 17."},
        {"oversized", "{% for n in (1..430) %}{{ routing.support_number }}{% endfor %}",
         "Taylor is calling about order 17."}
      ] do
    @label label
    @notice notice
    @expected expected
    test "a phone handoff with a #{label} briefing returns the caller to reception" do
      configure_text_to_speech(ready_on_start: false)

      plan = compile_plan(notice: @notice)

      plan =
        if @label == "rendered" do
          update_in(plan.participants["human-support"].name, fn _ -> "Support Desk" end)
        else
          plan
        end

      caller = Map.fetch!(plan.participants, "caller")
      support = Map.fetch!(plan.participants, "human-support")

      assert {:ok, %OutboundLegRequest{to: "+15550001001"}} =
               OutboundLegRequestResolver.resolve(plan, support, "rinc-probe")

      assert {:ok, room} =
               Vxpipe.CallEngine.TestCallStartup.start_call(plan,
                 archive: [
                   enabled: true,
                   writer: {CallEngine.TestCollectingArchiveWriter, self()},
                   maximum_pending_facts: 64,
                   retry_delay_ms: 5,
                   drain_timeout_ms: 1_000
                 ],
                 outbound_leg_connector:
                   {TestOutboundLegConnector,
                    if(@label == "rendered",
                      do: %{observer: self(), owner: self(), submission_status: :unknown},
                      else: self()
                    )}
               )

      caller_sink =
        start_supervised!({TestAudioOutputSink, observer: self()}, id: :phone_caller_sink)

      support_sink =
        start_supervised!({TestAudioOutputSink, observer: self()}, id: :phone_support_sink)

      assert {:ok, %ConnectionAttachment{admission: :main}} =
               attach(plan, room, caller, "caller-connection", caller_sink)

      assert_receive {:test_tts_transport_started, source_tts, _connection}, 2_000

      TestTextToSpeechTransport.deliver_control(
        source_tts,
        ~s({"type":"Connected","request_id":"source-ready"})
      )

      CallEngine.TestCallStartup.await_ready(plan.room_id)
      CallEngine.TestCallStartup.discard_setup_audio(caller_sink)

      if @label == "rendered" do
        assert {:ok, :started} =
                 CallEngine.keypad_input(
                   plan.tenant_id,
                   plan.room_id,
                   room.incarnation_id,
                   caller.participant_id,
                   "6",
                   %{source: :media_stream, event_id: "caller:6"}
                 )
      else
        begin_transfer(plan, room, caller, "phone-transfer")
      end

      assert_receive {:test_tts_transport_started, briefing_tts, _connection}, 2_000

      authority = room_authority(plan)
      support_id = support.participant_id

      assert {:ok, supervisor, _snapshot} =
               CallEngine.ParticipantSupervisor.lookup(plan.tenant_id, plan.room_id, support_id)

      assert {:ok, {:ignored, :transfer_in_progress}} =
               CallEngine.keypad_input(
                 plan.tenant_id,
                 plan.room_id,
                 room.incarnation_id,
                 caller.participant_id,
                 "9",
                 %{source: :media_stream, event_id: "busy"}
               )

      refute_transfer_preparation(authority, System.monotonic_time(:millisecond) + 250)

      refute_received {:test_outbound_leg_connect, _, _, _}

      TestTextToSpeechTransport.deliver_control(
        briefing_tts,
        ~s({"type":"Connected","request_id":"briefing-ready"})
      )

      assert_receive {:test_outbound_leg_connect, connector_task,
                      %OutboundLegRequest{
                        tenant_id: tenant_id,
                        actor_id: actor_id,
                        call_id: call_id,
                        room_id: room_id,
                        incarnation_id: incarnation_id,
                        participant_id: participant_id,
                        service_id: "primary-phone",
                        to: "+15550001001"
                      }, timeout},
                     2_000

      assert is_pid(connector_task)
      assert tenant_id == plan.tenant_id
      assert actor_id == plan.actor_id
      assert call_id == plan.call_id
      assert room_id == plan.room_id
      assert incarnation_id == room.incarnation_id
      assert participant_id == support.participant_id
      assert timeout > 0
      assert timeout <= 30_000

      await_transfer_preparation(authority, System.monotonic_time(:millisecond) + 2_000)

      assert {:ok,
              %ConnectionAttachment{
                admission: :transfer_preparation,
                transfer_attempt_id: attempt_id
              }} = attach(plan, room, support, "phone-leg", support_sink)

      variables = CallEngine.CallVariables.whereis(room.incarnation_id)
      if @label == "timeout", do: :sys.suspend(variables)

      try do
        assert :ok =
                 TestTransferConnection.control(
                   transfer_control(plan, room, support, attempt_id, :media_ready)
                 )
      after
        if @label == "timeout", do: :sys.resume(variables)
      end

      assert {:error, %Vxpipe.CallEngine.Error{code: :participant_transfer_not_ready}} =
               TestTransferConnection.control(
                 transfer_control(plan, room, support, attempt_id, :accept)
               )

      assert support.transfer_notice == @notice
      finish_private_briefing(briefing_tts, support_sink, @expected <> " " <> @phone_instruction)

      if @label in ["oversized", "timeout"] do
        assert_receive {:test_archive_fact, %{kind: :private_briefing_failed, payload: payload}},
                       1_000

        assert payload["reason"] ==
                 if(@label == "timeout", do: "timeout", else: "output_too_large")
      end

      assert_receive {:vxpipe_transfer_acceptance_ready, ^attempt_id}, 2_000
      state = :sys.get_state(authority)
      refute MapSet.member?(state.participant_ids, support_id)
      policy = CallEngine.MediaPolicy.Authority.snapshot(state.media_policy_authority)
      refute MapSet.member?(policy.present_participant_ids, support_id)

      refute_received {:test_archive_fact,
                       %{kind: :participant_joined, participant_id: ^support_id}}

      assert :ok =
               TestTransferConnection.control(
                 transfer_control(plan, room, support, attempt_id, :accept)
               )

      assert_receive {:vxpipe_transfer_active, ^attempt_id},
                     2_000

      state = :sys.get_state(authority)
      assert Map.fetch!(state.participant_supervisors, support_id) == supervisor
      assert MapSet.member?(state.participant_ids, support_id)

      assert_receive {:test_archive_fact,
                      %{kind: :participant_joined, participant_id: ^support_id}},
                     1_000

      unless @label == "rendered" do
        assert_receive {:vxpipe_event,
                        %ToolCallCompleted{
                          tool_call_id: "phone-transfer",
                          result: %{
                            "destination" => "human-support",
                            "status" => "completed"
                          }
                        }},
                       2_000
      end

      {presser, key, label} =
        if @label == "timeout", do: {caller, "7", "caller"}, else: {support, "9", "human-support"}

      assert {:ok, {:ignored, :no_matching_action}} =
               CallEngine.keypad_input(
                 plan.tenant_id,
                 plan.room_id,
                 room.incarnation_id,
                 caller.participant_id,
                 "9",
                 %{source: :media_stream, event_id: "caller:9"}
               )

      assert {:ok, :started} =
               CallEngine.keypad_input(
                 plan.tenant_id,
                 plan.room_id,
                 room.incarnation_id,
                 presser.participant_id,
                 key,
                 %{source: :media_stream, event_id: "staff:1"}
               )

      assert {:ok, {:ignored, :transfer_in_progress}} =
               CallEngine.keypad_input(
                 plan.tenant_id,
                 plan.room_id,
                 room.incarnation_id,
                 support.participant_id,
                 "9",
                 %{source: :media_stream, event_id: "staff:2"}
               )

      assert_receive {:test_archive_fact,
                      %{
                        kind: :keypad_pressed,
                        payload: %{"event_id" => "staff:2", "reason" => "transfer_in_progress"}
                      }}

      assert_receive {:test_tts_transport_started, next_tts, _}, 2_000

      expected_reason =
        case @label do
          "rendered" -> "Support Desk pressed 9."
          "timeout" -> "The caller pressed 7."
          "oversized" -> "human-support pressed 9."
        end

      assert :sys.get_state(authority).pending_participant_transfer.request.reason ==
               expected_reason

      TestTextToSpeechTransport.deliver_control(
        next_tts,
        ~s({"type":"Connected","request_id":"return-ready"})
      )

      assert_receive {:vxpipe_connection_unavailable, :participant_unavailable}, 2_000
      refute_received {:vxpipe_connection_unavailable, :speech_to_text_unavailable}

      assert :sys.get_state(authority).text_capability.activation_id !=
               plan.participants["reception"].activation_id

      assert_receive {:test_outbound_leg_disconnect, cleanup_worker, ^participant_id}, 2_000
      refute cleanup_worker == authority

      assert_receive {:test_archive_fact,
                      %{
                        kind: :participant_transfer_completed,
                        payload: %{
                          "trigger" => %{
                            "type" => "dtmf",
                            "key" => ^key,
                            "pressed_by" => ^label,
                            "event_id" => "staff:1"
                          }
                        }
                      }}
    end
  end

  for {response, public_reason, history_cause} <- [
        {:caller_id_rejected, :caller_id_rejected, "caller_id_rejected"},
        {:failed, :destination_disconnected, "destination_connection_unavailable"}
      ] do
    test "a #{response} dial fails once and records its transfer reason" do
      plan = compile_plan()
      caller = Map.fetch!(plan.participants, "caller")
      connector = {TestOutboundLegConnector, %{observer: self(), result: unquote(response)}}

      assert {:ok, room} =
               CallEngine.TestCallStartup.start_call(plan,
                 outbound_leg_connector: connector,
                 archive: [
                   enabled: true,
                   writer: {CallEngine.TestCollectingArchiveWriter, self()},
                   maximum_pending_facts: 64,
                   retry_delay_ms: 5,
                   drain_timeout_ms: 1_000
                 ]
               )

      sink = start_supervised!({TestAudioOutputSink, observer: self()})
      assert {:ok, _} = attach(plan, room, caller, "caller-connection", sink)
      CallEngine.TestCallStartup.await_ready(plan.room_id)
      begin_transfer(plan, room, caller, "single-dial")
      assert_receive {:test_outbound_leg_connect, _, _, _}, 2_000

      assert_receive {:vxpipe_transfer_progress, _,
                      %{phase: :recovered, reason: unquote(public_reason)}},
                     2_000

      assert_receive {:test_archive_fact,
                      %{
                        kind: :participant_transfer_failed,
                        payload: %{"cause" => unquote(history_cause)}
                      }},
                     2_000

      refute_received {:test_outbound_leg_connect, _, _, _}
    end
  end

  test "an unanswered phone destination is disconnected at the original transfer deadline" do
    plan = compile_plan(transfer_timeout_ms: 1_000)
    caller = Map.fetch!(plan.participants, "caller")

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call(plan,
               outbound_leg_connector: {TestOutboundLegConnector, self()}
             )

    caller_sink =
      start_supervised!({TestAudioOutputSink, observer: self()}, id: :deadline_caller_sink)

    assert {:ok, %ConnectionAttachment{admission: :main}} =
             attach(plan, room, caller, "caller-connection", caller_sink)

    assert_receive {:test_tts_transport_started, source_tts, _connection}, 2_000

    TestTextToSpeechTransport.deliver_control(
      source_tts,
      ~s({"type":"Connected","request_id":"source-ready"})
    )

    CallEngine.TestCallStartup.await_ready(plan.room_id)
    CallEngine.TestCallStartup.discard_setup_audio(caller_sink)

    begin_transfer(plan, room, caller, "deadline-phone-transfer")

    assert_receive {:test_tts_transport_started, _briefing_tts, _connection}, 2_000
    assert_receive {:test_outbound_leg_connect, _connector_task, request, timeout}, 2_000
    assert request.to == "+15550001001"
    assert timeout > 0
    assert timeout <= 1_000

    assert_receive {:vxpipe_event,
                    %ToolCallFailed{
                      tool_call_id: "deadline-phone-transfer",
                      reason: :tool_failed
                    }},
                   2_000

    assert_receive {:test_outbound_leg_disconnect, _cleanup_task, participant_id}, 2_000
    assert participant_id == request.participant_id
  end

  for {outcome, notice} <- [
        {:deadline, nil},
        {:cancellation, "{% if false %}Optional.{% endif %}"}
      ] do
    test "a blocked dial releases its allocated voice on #{outcome} and the caller can retry" do
      plan = compile_plan(transfer_timeout_ms: 2_000, notice: unquote(notice))
      caller = Map.fetch!(plan.participants, "caller")
      staff = Map.fetch!(plan.participants, "human-support")
      connector = {TestOutboundLegConnector, %{observer: self(), owner: self(), block?: true}}

      assert {:ok, room} =
               CallEngine.TestCallStartup.start_call(plan, outbound_leg_connector: connector)

      caller_sink = start_supervised!({TestAudioOutputSink, observer: self()}, id: :caller)
      staff_sink = start_supervised!({TestAudioOutputSink, observer: self()}, id: :staff)

      assert {:ok, %ConnectionAttachment{admission: :main}} =
               attach(plan, room, caller, "caller-connection", caller_sink)

      CallEngine.TestCallStartup.await_ready(plan.room_id)
      assert_receive {:test_tts_transport_started, _source, _}, 2_000
      begin_transfer(plan, room, caller, "blocked-staff-dial")

      assert_receive {:test_outbound_leg_connect, _dial, _request, _timeout}, 2_000
      assert_receive {:test_tts_transport_started, transport, _}, 2_000
      transport_monitor = Process.monitor(transport)

      voice =
        CallEngine.ParticipantCapabilitySupervisor.whereis_text_to_speech(
          plan.tenant_id,
          plan.room_id,
          staff.participant_id
        )

      assert is_pid(voice)
      voice_monitor = Process.monitor(voice)
      authority = room_authority(plan)
      pending = :sys.get_state(authority).pending_participant_transfer
      assert is_nil(pending.preparation)
      end_blocked_attempt(unquote(outcome), room, pending)
      assert_receive {:vxpipe_event, %ToolCallFailed{tool_call_id: "blocked-staff-dial"}}, 4_000
      assert_receive {:DOWN, ^voice_monitor, :process, ^voice, _}, 1_000
      assert_receive {:DOWN, ^transport_monitor, :process, ^transport, _}, 1_000

      assert {:ok, :started} =
               CallEngine.keypad_input(
                 plan.tenant_id,
                 plan.room_id,
                 room.incarnation_id,
                 caller.participant_id,
                 "6",
                 %{source: :media_stream, event_id: "retry-dial"}
               )

      assert_receive {:test_tts_transport_started, retry_tts, _}, 2_000
      assert_receive {:test_outbound_leg_connect, retry_dial, _, _}, 2_000
      send(retry_dial, :release_test_dial)
      await_transfer_preparation(authority, System.monotonic_time(:millisecond) + 2_000)

      assert {:ok,
              %ConnectionAttachment{
                admission: :transfer_preparation,
                transfer_attempt_id: attempt
              }} =
               attach(plan, room, staff, "phone-leg", staff_sink)

      assert :ok =
               TestTransferConnection.control(
                 transfer_control(plan, room, staff, attempt, :media_ready)
               )

      finish_private_briefing(
        retry_tts,
        staff_sink,
        "The caller pressed 6. " <> @phone_instruction
      )

      assert_receive {:vxpipe_transfer_acceptance_ready, ^attempt}, 2_000

      assert :ok =
               TestTransferConnection.control(
                 transfer_control(plan, room, staff, attempt, :accept)
               )

      assert_receive {:vxpipe_transfer_active, ^attempt}, 2_000
    end
  end

  defp end_blocked_attempt(:deadline, _room, _pending), do: :ok

  defp end_blocked_attempt(:cancellation, room, pending) do
    assert :ok =
             CallEngine.RoomTransferSupervisor.terminate(room.incarnation_id, pending.task.pid)
  end

  test "losing the exact outbound owner fails the pending transfer and retains the source" do
    plan = compile_plan()
    caller = Map.fetch!(plan.participants, "caller")
    reception = Map.fetch!(plan.participants, "reception")

    owner =
      start_supervised!(
        {Task, fn -> receive do: (:stop -> :ok) end},
        id: :failed_outbound_phone_owner
      )

    connector =
      {TestOutboundLegConnector,
       %{
         observer: self(),
         owner: owner
       }}

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call(plan, outbound_leg_connector: connector)

    caller_sink =
      start_supervised!({TestAudioOutputSink, observer: self()}, id: :owner_loss_caller_sink)

    assert {:ok, %ConnectionAttachment{admission: :main}} =
             attach(plan, room, caller, "caller-connection", caller_sink)

    assert_receive {:test_tts_transport_started, source_tts, _connection}, 2_000

    TestTextToSpeechTransport.deliver_control(
      source_tts,
      ~s({"type":"Connected","request_id":"source-ready"})
    )

    CallEngine.TestCallStartup.await_ready(plan.room_id)
    CallEngine.TestCallStartup.discard_setup_audio(caller_sink)

    begin_transfer(plan, room, caller, "owner-loss-phone-transfer")

    assert_receive {:test_tts_transport_started, _briefing_tts, _connection}, 2_000
    assert_receive {:test_outbound_leg_connect, _connector_task, request, _timeout}, 2_000

    monitor = Process.monitor(owner)
    send(owner, :stop)
    assert_receive {:DOWN, ^monitor, :process, ^owner, :normal}, 2_000

    assert_receive {:vxpipe_event,
                    %ToolCallFailed{
                      tool_call_id: "owner-loss-phone-transfer",
                      reason: :tool_failed
                    }},
                   2_000

    assert_receive {:test_outbound_leg_disconnect, _cleanup_task, participant_id}, 2_000
    assert participant_id == request.participant_id

    assert {:ok, source} =
             CallEngine.participant_snapshot(
               plan.tenant_id,
               plan.room_id,
               reception.participant_id
             )

    assert source.participant_id == reception.participant_id
  end

  defp compile_plan(options \\ []) do
    transfer_timeout_ms = Keyword.get(options, :transfer_timeout_ms, 30_000)

    assert {:ok, flow} =
             FlowDefinition.new(
               %{
                 schema_version: FlowDefinition.schema_version(),
                 wait_sounds: %{call_setup: nil},
                 incoming_call: %{caller: "caller", handled_by: "reception"},
                 defaults: %{
                   model_type: "llm",
                   capabilities: %{
                     speech_to_text: %{provider: "morse", model: "morse"},
                     text_to_speech: %{
                       provider: "deepgram",
                       model: "flux-test-voice",
                       options: %{encoding: "linear16", sample_rate: 48_000}
                     }
                   }
                 },
                 call_variables: %{
                   sections: %{
                     "routing" => %{
                       schema: %{
                         "type" => "object",
                         "properties" => %{
                           "support_number" => %{"type" => ["string", "null"]}
                         },
                         "additionalProperties" => false
                       }
                     }
                   }
                 },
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
                     capabilities: %{
                       model_inference: %{provider: "fixture", model: "test:scripted"},
                       text_to_speech: %{
                         provider: "deepgram",
                         model: "flux-test-voice",
                         options: %{
                           encoding: "linear16",
                           sample_rate: 48_000
                         }
                       }
                     },
                     tools: %{},
                     keypad_actions: %{
                       "caller" => %{"6" => %{type: "transfer", participant: "human-support"}}
                     },
                     transfers: ["human-support"]
                   },
                   "human-support" => %{
                     type: "human",
                     description: "A human support specialist",
                     connection: %{
                       service: "primary-phone",
                       mode: "dial",
                       caller_id: %{type: "number", number: "+15550001201"},
                       number_from_variable: %{
                         section: "routing",
                         variable: "support_number"
                       }
                     },
                     keypad_actions: %{
                       "caller" => %{"7" => %{type: "transfer", participant: "reception"}},
                       "self" => %{"9" => %{type: "transfer", participant: "reception"}}
                     },
                     transfer_notice: Keyword.get(options, :notice, "This call is recorded.")
                   }
                 },
                 transfer_policy: %{attempt_timeout_ms: transfer_timeout_ms},
                 limits: %{max_duration_ms: 60_000}
               },
               resource_id: "phone-transfer-flow",
               revision: 1
             )

    assert {:ok, invocation} =
             CallInvocation.new(
               %{
                 flow: %{id: "phone-transfer-flow", revision: 1},
                 initial_variables: %{
                   "routing" => %{"support_number" => "+15550001001"}
                 },
                 transport: %{type: "web"}
               },
               tenant_id: "tenant-phone-transfer",
               actor_id: "actor-phone-transfer",
               call_id: unique_id("call"),
               room_id: unique_id("room")
             )

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(flow, invocation, %{
               host_tools: %{}
             })

    plan
  end

  defp begin_transfer(plan, room, caller, tool_call_id) do
    assert :ok =
             Vxpipe.CallEngine.TestTransferConnection.send_text(
               send_command(plan, room, caller, "Please connect me to human support.")
             )

    assert_receive {:test_agent_runtime_stream, source_provider, _request}, 2_000

    assert {:ok, transfer_call} =
             ToolCall.new(
               id: tool_call_id,
               name: "transfer",
               arguments: %{
                 "destination" => "human-support",
                 "reason" => "Taylor is calling about order 17."
               }
             )

    assert {:ok, response} = ModelResponse.new(text: "", tool_calls: [transfer_call])
    send(source_provider, {:test_agent_runtime_response, {:ok, response}})
  end

  defp attach(plan, room, participant, connection_id, output_sink) do
    assert {:ok, command} =
             AttachConnection.new(
               tenant_id: plan.tenant_id,
               actor_id: plan.actor_id,
               room_id: plan.room_id,
               incarnation_id: room.incarnation_id,
               participant_id: participant.participant_id,
               connection_id: connection_id,
               deadline: future_deadline()
             )

    TestTransferConnection.attach(command, output_sink)
  end

  defp send_command(plan, room, caller, content) do
    assert {:ok, command} =
             SendText.new(
               tenant_id: plan.tenant_id,
               actor_id: plan.actor_id,
               room_id: plan.room_id,
               incarnation_id: room.incarnation_id,
               participant_id: caller.participant_id,
               connection_id: "caller-connection",
               correlation_id: unique_id("turn"),
               content: content,
               deadline: future_deadline()
             )

    command
  end

  defp transfer_control(plan, room, participant, attempt_id, action) do
    assert {:ok, command} =
             ParticipantTransferControl.new(
               tenant_id: plan.tenant_id,
               actor_id: plan.actor_id,
               room_id: plan.room_id,
               incarnation_id: room.incarnation_id,
               participant_id: participant.participant_id,
               connection_id: "phone-leg",
               attempt_id: attempt_id,
               action: action,
               deadline: future_deadline()
             )

    command
  end

  defp finish_private_briefing(briefing_tts, support_sink, expected) do
    assert_receive {:test_tts_control, ^briefing_tts, speak}, 2_000
    assert JSON.decode!(speak)["text"] == expected
    assert_receive {:test_tts_control, ^briefing_tts, _flush}, 2_000

    TestTextToSpeechTransport.deliver_control(
      briefing_tts,
      ~s({"type":"SpeechStarted","request_id":"req","speech_id":"private-briefing"})
    )

    TestTextToSpeechTransport.deliver_audio(briefing_tts, <<1, 0, 2, 0>>)

    TestTextToSpeechTransport.deliver_control(
      briefing_tts,
      ~s({"type":"SpeechMetadata","request_id":"req","speech_id":"private-briefing"})
    )

    assert_receive {:test_audio_output, ^support_sink, _frame}, 2_000
    assert_receive {:test_audio_output_finish, ^support_sink, _turn}, 2_000
    assert :ok = TestAudioOutputSink.playback_started(support_sink)
    assert :ok = TestAudioOutputSink.playback_completed(support_sink)
  end

  defp configure_text_to_speech(wire_options) do
    settings = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)
    text_to_speech = Keyword.fetch!(settings, :text_to_speech)
    providers = Keyword.fetch!(text_to_speech, :providers)

    provider_settings =
      providers
      |> Map.fetch!(Vxpipe.Providers.Deepgram.TTSSession)
      |> Keyword.put(:wire_options, Keyword.put(wire_options, :observer, self()))

    Application.put_env(
      :vxpipe_call_engine,
      Vxpipe.CallEngine.Application,
      text_to_speech
      |> Keyword.put(
        :providers,
        Map.put(providers, Vxpipe.Providers.Deepgram.TTSSession, provider_settings)
      )
      |> then(&Keyword.put(settings, :text_to_speech, &1))
    )
  end

  defp refute_transfer_preparation(authority, deadline) do
    case :sys.get_state(authority).pending_participant_transfer do
      %{preparation: nil} ->
        if System.monotonic_time(:millisecond) < deadline do
          receive do
          after
            10 -> refute_transfer_preparation(authority, deadline)
          end
        end

      _prepared ->
        flunk("transfer preparation completed before private text-to-speech was ready")
    end
  end

  defp await_transfer_preparation(authority, deadline) do
    case :sys.get_state(authority).pending_participant_transfer do
      %{preparation: preparation} when not is_nil(preparation) ->
        :ok

      _pending ->
        assert System.monotonic_time(:millisecond) < deadline,
               "transfer preparation did not finish after private text-to-speech became ready"

        receive do
        after
          10 -> await_transfer_preparation(authority, deadline)
        end
    end
  end

  defp room_authority(plan) do
    [{authority, _value}] =
      Registry.lookup(Vxpipe.CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})

    authority
  end

  defp future_deadline, do: DateTime.add(DateTime.utc_now(), 5, :second)

  defp unique_id(prefix) do
    "#{prefix}-#{System.unique_integer([:positive, :monotonic])}"
  end
end
