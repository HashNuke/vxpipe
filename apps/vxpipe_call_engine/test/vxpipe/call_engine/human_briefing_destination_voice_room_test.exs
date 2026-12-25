defmodule Vxpipe.CallEngine.HumanBriefingDestinationVoiceRoomTest do
  @moduledoc false
  use ExUnit.Case, async: false

  alias Vxpipe.AgentRuntime.{ModelResponse, ToolCall}
  alias Vxpipe.CallEngine
  alias Vxpipe.CallEngine.Archive.Fact

  alias Vxpipe.CallEngine.{
    FlowDefinition,
    CallInvocation,
    ConnectionAttachment,
    FlowDefinitionCompiler,
    TestAudioOutputSink,
    TestTransferConnection,
    TestCollectingArchiveWriter,
    TestSelectiveAgentRuntimeModelProvider,
    TestTextToSpeechTransport,
    TestSpeechToTextTransport
  }

  alias Vxpipe.CallEngine.Command.{AttachConnection, ParticipantTransferControl, SendText}
  alias Vxpipe.CallEngine.Event.ToolCallFailed
  alias Vxpipe.CallEngine.Flow.CapabilitySelection
  alias Vxpipe.Providers.MorseCode.DuplexSTSSession

  @source_voice "flux-source-voice"
  @call_voice "flux-call-voice"
  @staff_voice "flux-staff-voice"
  @billing_voice "flux-billing-voice"

  setup do
    original = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    agent_runtime =
      original
      |> Keyword.fetch!(:agent_runtime)
      |> Keyword.put(:implementation, :agent_runtime)
      |> Keyword.put(:fixture, {TestSelectiveAgentRuntimeModelProvider, [owner: self()]})

    speech_to_text = [
      providers: %{
        Vxpipe.Providers.Deepgram.STTSession => [
          enabled: true,
          wire_module: TestSpeechToTextTransport,
          wire_options: [observer: self(), ready_on_start: true],
          media_ingress: [
            maximum_frames: 50,
            maximum_bytes: 65_536,
            maximum_age_ms: 1_000,
            maximum_consecutive_overflows: 10
          ]
        ]
      }
    ]

    text_to_speech = [
      providers: %{
        Vxpipe.Providers.Deepgram.TTSSession => [
          enabled: true,
          wire_module: TestTextToSpeechTransport,
          wire_options: [observer: self(), ready_on_start: true],
          maximum_requests: 8
        ]
      }
    ]

    speech_to_speech = [
      providers: %{
        DuplexSTSSession => [enabled: true],
        Vxpipe.Providers.MorseCode.STSSession => [enabled: true]
      }
    ]

    Application.put_env(
      :vxpipe_call_engine,
      Vxpipe.CallEngine.Application,
      original
      |> Keyword.put(:agent_runtime, agent_runtime)
      |> Keyword.put(:text_to_speech, text_to_speech)
      |> Keyword.put(:speech_to_text, speech_to_text)
      |> Keyword.put(:speech_to_speech, speech_to_speech)
    )

    on_exit(fn ->
      Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, original)
    end)

    :ok
  end

  for {source, expected_text} <- [
        llm: "Taylor is calling about order 17. This call is recorded.",
        sts: "The caller pressed 6. This call is recorded.",
        entry: "The caller pressed 1. This call is recorded."
      ],
      {voice, model} <- [call_default: @call_voice, staff_override: @staff_voice] do
    test "staff hear the #{voice} briefing and own its usage after a transfer from #{source}" do
      {plan, room, caller_sink, support_sink, briefing_tts, briefing_connection, attempt} =
        start_briefing_case(unquote(source), unquote(voice), "transfer-to-staff")

      support = Map.fetch!(plan.participants, "human-support")
      assert transport_model(briefing_connection) == unquote(model)
      briefing_id = finish_private_briefing(briefing_tts, support_sink, unquote(expected_text))
      refute_received {:test_audio_output, ^caller_sink, %{correlation_id: ^briefing_id}}
      assert_receive {:vxpipe_transfer_acceptance_ready, ^attempt}, 2_000

      assert :ok =
               TestTransferConnection.control(
                 transfer_control(plan, room, support, attempt, :accept)
               )

      assert_receive {:vxpipe_transfer_active, ^attempt}, 2_000

      selection = support.capabilities.text_to_speech
      assert selection.model == unquote(model)
      integration_id = CapabilitySelection.identity(selection, plan.tenant_id)

      for fact <- collect_tts_usage(2) do
        assert fact.call_id == plan.call_id
        assert fact.participant_id == support.participant_id
        assert fact.payload["provider"]["integration_id"] == integration_id
        assert fact.payload["provider"]["request_id"] == "private-briefing"
      end
    end
  end

  test "a failed staff handoff restores the receptionist voice and billing speaks its first message" do
    plan = compile_billing_retry_plan()
    caller = Map.fetch!(plan.participants, "caller")
    support = Map.fetch!(plan.participants, "human-support")
    billing = Map.fetch!(plan.participants, "billing")

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call(plan, archive: archive_options())

    caller_sink = start_supervised!({TestAudioOutputSink, observer: self()}, id: :caller)
    support_sink = start_supervised!({TestAudioOutputSink, observer: self()}, id: :staff)

    assert {:ok, _} = attach_ready(plan, room, caller, "caller-connection", caller_sink)
    assert_receive {:test_tts_transport_started, source_tts, source_connection}, 2_000
    assert transport_model(source_connection) == @source_voice

    TestTextToSpeechTransport.deliver_control(
      source_tts,
      ~s({"type":"Connected","request_id":"source-ready"})
    )

    discard_setup(caller_sink)
    assert :ok = GenServer.call(caller_sink, {:defer_drain, true})

    # Announced transfer to staff: the caller announcement uses the source voice.
    assert :ok =
             Vxpipe.CallEngine.TestTransferConnection.send_text(
               send_command(plan, room, caller, "Please connect me to human support.")
             )

    assert_receive {:test_agent_runtime_stream, provider, _request}, 2_000

    assert {:ok, transfer_call} =
             ToolCall.new(
               id: "human-transfer-before-retry",
               name: "transfer",
               arguments: %{
                 "destination" => "human-support",
                 "reason" => "Taylor is calling about order 17.",
                 "announcement" => "One moment, connecting you."
               }
             )

    assert {:ok, response} = ModelResponse.new(text: "", tool_calls: [transfer_call])
    send(provider, {:test_agent_runtime_response, {:ok, response}})

    # Announcement playback to the caller on the source voice.
    assert_receive {:test_tts_control, ^source_tts, speak}, 2_000
    assert JSON.decode!(speak)["text"] == "One moment, connecting you."
    assert_receive {:test_tts_control, ^source_tts, _flush}, 2_000

    TestTextToSpeechTransport.deliver_control(
      source_tts,
      ~s({"type":"SpeechStarted","request_id":"req","speech_id":"caller-announcement"})
    )

    TestTextToSpeechTransport.deliver_audio(source_tts, <<1, 0, 2, 0>>)

    TestTextToSpeechTransport.deliver_control(
      source_tts,
      ~s({"type":"SpeechMetadata","request_id":"req","speech_id":"caller-announcement"})
    )

    assert_receive {:test_audio_output, ^caller_sink, _frame}, 2_000
    assert_receive {:test_audio_output_finish, ^caller_sink, _turn}, 2_000
    assert :ok = TestAudioOutputSink.playback_started(caller_sink)
    assert :ok = TestAudioOutputSink.playback_completed(caller_sink)
    assert_receive {:test_audio_output_drain, ^caller_sink}, 2_000
    assert :ok = GenServer.call(caller_sink, :complete_drain)
    assert :ok = GenServer.call(caller_sink, {:defer_drain, false})
    assert :ok = GenServer.call(caller_sink, {:defer_drain, false})

    # Private briefing uses the destination (call-default) voice, never source.
    assert_receive {:test_tts_transport_started, briefing_tts, briefing_connection}, 2_000
    assert transport_model(briefing_connection) == @call_voice
    refute transport_model(briefing_connection) == @source_voice

    assert {:ok, %ConnectionAttachment{transfer_attempt_id: attempt}} =
             attach_ready(plan, room, support, "support-connection", support_sink)

    assert :ok =
             TestTransferConnection.control(
               transfer_control(plan, room, support, attempt, :media_ready)
             )

    finish_private_briefing(
      briefing_tts,
      support_sink,
      "Taylor is calling about order 17. This call is recorded."
    )

    assert_receive {:vxpipe_transfer_acceptance_ready, ^attempt}, 2_000

    usage = collect_tts_usage(4)

    briefing_usage =
      Enum.filter(usage, fn fact ->
        fact.payload["provider"]["request_id"] == "private-briefing"
      end)

    announcement_usage =
      Enum.filter(usage, fn fact ->
        fact.payload["provider"]["request_id"] == "caller-announcement"
      end)

    assert length(briefing_usage) == 2
    assert length(announcement_usage) == 2
    assert hd(briefing_usage).participant_id == support.participant_id
    assert hd(announcement_usage).participant_id == plan.participants["reception"].participant_id

    # Drop the original renderer during the pending handoff. Recovery must
    # construct a new source voice from the receptionist's selection.
    authority = room_authority(plan)
    state = :sys.get_state(authority)
    source_capability = state.text_to_speech_capability.pid
    source_monitor = Process.monitor(source_capability)
    TestTextToSpeechTransport.disconnect(source_tts, :test_disconnect)
    assert_receive {:DOWN, ^source_monitor, :process, ^source_capability, _}, 2_000

    pending = state.pending_participant_transfer
    send(authority, {:vxpipe_participant_transfer_deadline, pending.task.ref})
    assert_receive {:test_tts_transport_started, restored_tts, restored_connection}, 2_000
    assert restored_tts != source_tts
    assert transport_model(restored_connection) == @source_voice

    assert_receive {:vxpipe_event, %ToolCallFailed{tool_call_id: "human-transfer-before-retry"}},
                   2_000

    # Next first message: transfer to billing, whose fixed greeting uses its own
    # voice, distinguishable from both the source and the briefing voices.
    assert {:ok, :started} =
             CallEngine.keypad_input(
               plan.tenant_id,
               plan.room_id,
               room.incarnation_id,
               caller.participant_id,
               "2",
               %{source: :media_stream, event_id: "retry-billing"}
             )

    assert_receive {:test_tts_transport_started, billing_tts, billing_connection}, 2_000
    assert transport_model(billing_connection) == @billing_voice
    refute transport_model(billing_connection) == @source_voice
    refute transport_model(billing_connection) == @call_voice

    assert_receive {:test_tts_control, ^billing_tts, greeting}, 2_000
    assert JSON.decode!(greeting)["text"] == "Billing is ready."
    assert_receive {:test_tts_control, ^billing_tts, _flush}, 2_000

    TestTextToSpeechTransport.deliver_control(
      billing_tts,
      ~s({"type":"SpeechStarted","request_id":"req","speech_id":"billing-greeting"})
    )

    TestTextToSpeechTransport.deliver_audio(billing_tts, <<1, 0, 2, 0>>)

    TestTextToSpeechTransport.deliver_control(
      billing_tts,
      ~s({"type":"SpeechMetadata","request_id":"req","speech_id":"billing-greeting"})
    )

    assert_receive {:test_audio_output, ^caller_sink, _frame}, 2_000
    assert_receive {:test_audio_output_finish, ^caller_sink, _turn}, 2_000
    assert :ok = TestAudioOutputSink.playback_started(caller_sink)
    assert :ok = TestAudioOutputSink.playback_completed(caller_sink)
    assert billing.capabilities.text_to_speech.model == @billing_voice
  end

  defp start_briefing_case(:llm, voice, tool_id) do
    plan = compile_llm_plan(voice)
    caller = Map.fetch!(plan.participants, "caller")

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call(plan, archive: archive_options())

    caller_sink =
      start_supervised!({TestAudioOutputSink, observer: self()}, id: {:llm_caller, make_ref()})

    assert {:ok, _} = attach_ready(plan, room, caller, "caller-connection", caller_sink)
    assert_receive {:test_tts_transport_started, source_tts, source_connection}, 2_000
    assert transport_model(source_connection) == @source_voice

    TestTextToSpeechTransport.deliver_control(
      source_tts,
      ~s({"type":"Connected","request_id":"source-ready"})
    )

    begin_transfer(plan, room, caller, tool_id)
    attach_staff(plan, room, caller_sink)
  end

  defp start_briefing_case(:sts, voice, _tool_id) do
    plan = compile_sts_plan(voice)
    caller = Map.fetch!(plan.participants, "caller")

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call(plan, archive: archive_options())

    caller_sink =
      start_supervised!({TestAudioOutputSink, observer: self()}, id: {:sts_caller, make_ref()})

    track = %{track_id: "microphone", codec: :linear16, sample_rate: 16_000, channels: 1}

    assert {:ok, _} =
             TestTransferConnection.attach(
               attachment_command(plan, room, caller, "caller-connection"),
               caller_sink,
               input_track: track
             )

    Vxpipe.CallEngine.TestCallStartup.await_ready(plan.room_id)

    assert {:ok, :started} =
             CallEngine.keypad_input(
               plan.tenant_id,
               plan.room_id,
               room.incarnation_id,
               caller.participant_id,
               "6",
               %{source: :media_stream, event_id: "sts:6"}
             )

    await_transfer_preparation(room_authority(plan), System.monotonic_time(:millisecond) + 2_000)
    attach_staff(plan, room, caller_sink)
  end

  defp start_briefing_case(:entry, voice, _tool_id) do
    {plan, room, caller_sink} = start_entry_menu(voice)

    await_transfer_preparation(room_authority(plan), System.monotonic_time(:millisecond) + 2_000)
    attach_staff(plan, room, caller_sink)
  end

  defp attach_staff(plan, room, caller_sink) do
    support = Map.fetch!(plan.participants, "human-support")
    support_sink = start_supervised!({TestAudioOutputSink, observer: self()}, id: :staff)
    assert_receive {:test_tts_transport_started, briefing_tts, briefing_connection}, 2_000

    assert {:ok, %ConnectionAttachment{transfer_attempt_id: attempt}} =
             attach_ready(plan, room, support, "support-connection", support_sink)

    assert :ok =
             TestTransferConnection.control(
               transfer_control(plan, room, support, attempt, :media_ready)
             )

    {plan, room, caller_sink, support_sink, briefing_tts, briefing_connection, attempt}
  end

  defp compile_llm_plan(voice), do: compile_flow(llm_source(voice))

  defp compile_sts_plan(voice) do
    reception = %{
      type: "agent",
      model_type: "speech_to_speech",
      prompt: "Route callers safely.",
      capabilities: %{speech_to_speech: %{provider: "morse", model: "morse-duplex"}},
      keypad_actions: %{caller: %{"6" => %{type: "transfer", participant: "human-support"}}},
      transfers: ["human-support"]
    }

    base_source(voice)
    |> put_in([:defaults, :model_type], "speech_to_speech")
    |> put_in([:participants, "reception"], reception)
    |> compile_flow()
  end

  defp compile_billing_retry_plan do
    billing = %{
      type: "agent",
      prompt: "Handle billing.",
      first_message: %{mode: "fixed", text: "Billing is ready."},
      capabilities: %{
        model_inference: %{provider: "fixture", model: "test:scripted"},
        text_to_speech: tts(@billing_voice)
      }
    }

    llm_source(:call_default)
    |> put_in([:participants, "reception", :transfers], ["human-support", "billing"])
    |> put_in([:participants, "reception", :keypad_actions], %{
      caller: %{"2" => %{type: "transfer", participant: "billing"}}
    })
    |> put_in([:participants, "billing"], billing)
    |> compile_flow()
  end

  defp llm_source(voice) do
    reception = %{
      type: "agent",
      prompt: "Route callers safely.",
      capabilities: %{
        model_inference: %{provider: "fixture", model: "test:scripted"},
        text_to_speech: tts(@source_voice)
      },
      transfers: ["human-support"]
    }

    base_source(voice)
    |> put_in([:defaults, :capabilities, :speech_to_text], %{provider: "morse", model: "morse"})
    |> put_in([:participants, "reception"], reception)
  end

  defp base_source(voice) do
    direct = %{
      type: "human",
      connection: %{service: "web", mode: "receive", admission: "start_call"}
    }

    staff = %{
      type: "human",
      description: "A human support specialist",
      connection: %{service: "web", mode: "receive", admission: "transfer"},
      transfer_notice: "This call is recorded."
    }

    source = %{
      schema_version: FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "reception"},
      wait_sounds: %{call_setup: nil},
      defaults: %{model_type: "llm", capabilities: %{text_to_speech: tts(@call_voice)}},
      participants: %{"caller" => direct, "reception" => direct, "human-support" => staff},
      transfer_policy: %{attempt_timeout_ms: 30_000},
      limits: %{max_duration_ms: 60_000}
    }

    case voice do
      :call_default ->
        source

      :staff_override ->
        put_in(source, [:participants, "human-support", :capabilities], %{
          text_to_speech: tts(@staff_voice)
        })
    end
  end

  defp tts(model),
    do: %{
      provider: "deepgram",
      model: model,
      options: %{encoding: "linear16", sample_rate: 48_000}
    }

  defp compile_flow(source) do
    assert {:ok, flow} = FlowDefinition.new(source, resource_id: "briefing-flow", revision: 1)

    if Map.has_key?(source.participants, "__entry__") do
      assert [[%{owner: "human-support", purpose: :staff_briefing}]] =
               Vxpipe.CallEngine.Flow.CapabilityRequirements.credential_groups(flow)
    end

    assert {:ok, invocation} =
             CallInvocation.new(
               %{flow: %{id: "briefing-flow", revision: 1}, transport: %{type: "web"}},
               tenant_id: "tenant-briefing",
               actor_id: "actor-briefing",
               room_id: unique_id("room"),
               call_id: unique_id("call")
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})
    plan
  end

  defp start_entry_menu(voice) do
    entry = %{
      type: "entry",
      wait_for_key_ms: 1_000,
      keypad_actions: %{caller: %{"1" => %{type: "transfer", participant: "human-support"}}}
    }

    source =
      base_source(voice)
      |> Map.put(:wait_sounds, nil)
      |> put_in([:participants, "__entry__"], entry)

    # An Entry menu with only a staff override has no call-wide briefing voice.
    source =
      if voice == :staff_override,
        do: put_in(source, [:defaults, :capabilities], %{}),
        else: source

    plan = compile_flow(source)
    caller = Map.fetch!(plan.participants, plan.entry_caller)

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call(plan, archive: archive_options())

    sink = start_supervised!({TestAudioOutputSink, observer: self()})

    assert {:ok, _} =
             TestTransferConnection.attach(
               attachment_command(plan, room, caller, "caller-connection"),
               sink
             )

    await_entry_menu(plan, 1_000)

    assert {:ok, :started} =
             CallEngine.keypad_input(
               plan.tenant_id,
               plan.room_id,
               room.incarnation_id,
               caller.participant_id,
               "1",
               %{source: :media_stream, event_id: "caller:1"}
             )

    {plan, room, sink}
  end

  defp await_entry_menu(plan, timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    await_entry_menu_status(plan, deadline)
  end

  defp await_entry_menu_status(plan, deadline) do
    unless :sys.get_state(room_authority(plan)).startup.status == :waiting_for_key do
      assert System.monotonic_time(:millisecond) < deadline, "Entry never began waiting"
      await_entry_menu_status(plan, deadline)
    end
  end

  defp attach_ready(plan, room, participant, connection_id, output_sink) do
    with {:ok, attachment} <-
           TestTransferConnection.attach(
             attachment_command(plan, room, participant, connection_id),
             output_sink
           ) do
      if participant.flow_key == plan.entry_caller,
        do: Vxpipe.CallEngine.TestCallStartup.await_ready(plan.room_id)

      {:ok, attachment}
    end
  end

  defp attachment_command(plan, room, participant, connection_id) do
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

    command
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

  defp await_transfer_preparation(authority, deadline) do
    case :sys.get_state(authority).pending_participant_transfer do
      %{preparation: preparation} when not is_nil(preparation) ->
        :ok

      _pending ->
        assert System.monotonic_time(:millisecond) < deadline,
               "the authoritative transfer preparation did not finish"

        receive do
        after
          10 -> await_transfer_preparation(authority, deadline)
        end
    end
  end

  defp transfer_control(plan, room, participant, attempt_id, action, overrides \\ []) do
    assert {:ok, command} =
             ParticipantTransferControl.new(
               Keyword.merge(
                 [
                   tenant_id: plan.tenant_id,
                   actor_id: plan.actor_id,
                   room_id: plan.room_id,
                   incarnation_id: room.incarnation_id,
                   participant_id: participant.participant_id,
                   connection_id: "support-connection",
                   attempt_id: attempt_id,
                   action: action,
                   deadline: future_deadline()
                 ],
                 overrides
               )
             )

    command
  end

  defp room_authority(plan) do
    assert [{authority, _}] =
             Registry.lookup(Vxpipe.CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})

    authority
  end

  defp finish_private_briefing(briefing_tts, support_sink, expected_text) do
    assert_receive {:test_tts_control, ^briefing_tts, speak}, 2_000
    assert JSON.decode!(speak)["text"] == expected_text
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

    assert_receive {:test_audio_output, ^support_sink, %{correlation_id: briefing_id}}, 2_000
    assert_receive {:test_audio_output_finish, ^support_sink, _turn}, 2_000
    assert :ok = TestAudioOutputSink.playback_started(support_sink)
    assert :ok = TestAudioOutputSink.playback_completed(support_sink)
    briefing_id
  end

  defp discard_setup(sink) do
    receive do
      {:test_audio_output_drain, ^sink} ->
        discard_setup(sink)

      {:test_audio_output, ^sink, _} ->
        discard_setup(sink)

      {:test_audio_output_finish, ^sink, _} ->
        discard_setup(sink)

      {:test_audio_output_interrupt, ^sink, _, _} ->
        discard_setup(sink)

      {:test_archive_fact, %{payload: %{"trigger" => %{"type" => "entry"}}}} ->
        discard_setup(sink)
    after
      0 -> :ok
    end
  end

  defp transport_model(connection) do
    URI.decode_query(URI.parse(connection.url).query)["model"]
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

  defp collect_tts_usage(count, facts \\ [])

  defp collect_tts_usage(0, facts), do: Enum.reverse(facts)

  defp collect_tts_usage(count, facts) do
    receive do
      {:test_archive_fact,
       %Fact{kind: :usage_observed, payload: %{"capability" => "text_to_speech"}} = fact} ->
        collect_tts_usage(count - 1, [fact | facts])

      {:test_archive_fact, %Fact{}} ->
        collect_tts_usage(count, facts)
    after
      2_000 -> flunk("timed out waiting for briefing usage")
    end
  end

  defp future_deadline, do: DateTime.add(DateTime.utc_now(), 5, :second)

  defp unique_id(prefix) do
    "#{prefix}-#{System.unique_integer([:positive, :monotonic])}"
  end
end
