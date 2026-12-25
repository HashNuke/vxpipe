defmodule Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.HumanDestinationPreparerTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine.{
    CallInvocation,
    FlowDefinition,
    FlowDefinitionCompiler,
    ParticipantCapabilitySupervisor,
    RoomCapabilitySupervisor,
    RoomParticipantSupervisor,
    RoomRegistry
  }

  alias Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.{
    Cleanup,
    HumanDestinationPreparer,
    Runtime
  }

  alias Vxpipe.CallEngine.Tool.ParticipantTransfer.Request
  alias Vxpipe.Providers.Deepgram.TTSSession, as: TTSFluxSession
  alias Vxpipe.Providers.Deepgram.STTSession, as: FluxSession

  setup do
    original = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    text_to_speech = [
      providers: %{
        TTSFluxSession => [
          enabled: true,
          wire_module: Vxpipe.CallEngine.TestTextToSpeechTransport,
          wire_options: [observer: self(), ready_on_start: true],
          maximum_requests: 2
        ]
      }
    ]

    Application.put_env(
      :vxpipe_call_engine,
      Vxpipe.CallEngine.Application,
      Keyword.put(original, :text_to_speech, text_to_speech)
    )

    on_exit(fn ->
      Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, original)
    end)

    :ok
  end

  test "destination lookup binds destination voice and preserves source lookup" do
    plan = compile_plan()
    destination = Map.fetch!(plan.participants, "human-support")
    request = request(plan, destination)

    runtime = %Runtime{plan: plan, startup_options: startup_options()}

    assert {:ok, source} = Runtime.source_text_to_speech(runtime, request)
    assert source.participant_id != destination.participant_id

    assert {:ok, dest_voice} = Runtime.destination_text_to_speech(runtime, destination)
    assert dest_voice.participant_id == destination.participant_id
    assert dest_voice.call_id == plan.call_id
    assert dest_voice.provider != nil
  end

  test "a missing destination voice never dials" do
    plan = compile_plan()
    destination = Map.fetch!(plan.participants, "human-support")
    # Simulate a missing briefing voice without going through the compiler gate.
    destination = %{destination | capabilities: %{destination.capabilities | text_to_speech: nil}}
    request = request(plan, destination)
    runtime = %Runtime{plan: plan, startup_options: startup_options()}

    incarnation = unique_id("rinc-voice-missing")
    start_room_supervisors(incarnation)
    request = %{request | incarnation_id: incarnation}

    assert {:error, :destination_text_to_speech_unavailable} =
             HumanDestinationPreparer.prepare(
               request,
               runtime,
               destination,
               System.monotonic_time(:millisecond) + 1_000
             )

    refute_received {:test_outbound_leg_connect, _, _, _}

    assert ParticipantCapabilitySupervisor.whereis_text_to_speech(
             request.tenant_id,
             request.room_id,
             destination.participant_id
           ) ==
             nil
  end

  test "a voice startup conflict discards only the new participant" do
    plan = compile_plan()
    staff = Map.fetch!(plan.participants, "human-support")
    incarnation = unique_id("rinc-voice-conflict")
    participants = start_room_supervisors(incarnation)
    request = %{request(plan, staff) | incarnation_id: incarnation}
    runtime = %Runtime{plan: plan, startup_options: startup_options()}

    key = {:speech, request.tenant_id, request.room_id, staff.participant_id, :tts}
    assert {:ok, _} = Registry.register(RoomRegistry, key, nil)
    deadline = System.monotonic_time(:millisecond) + 2_000

    assert {:error, :destination_text_to_speech_unavailable} =
             HumanDestinationPreparer.prepare(request, runtime, staff, deadline)

    assert DynamicSupervisor.which_children(participants) == []

    assert ParticipantCapabilitySupervisor.whereis_text_to_speech(
             request.tenant_id,
             request.room_id,
             staff.participant_id
           ) ==
             self()
  end

  test "a destination voice that disconnects before readiness never starts the dial" do
    plan = compile_plan()
    staff = Map.fetch!(plan.participants, "human-support")
    incarnation = unique_id("rinc-voice-failure")
    start_room_supervisors(incarnation)
    request = %{request(plan, staff) | incarnation_id: incarnation}

    options =
      startup_options()
      |> put_in(
        [:text_to_speech, :providers, TTSFluxSession, :wire_options, :ready_on_start],
        false
      )
      |> Keyword.put(
        :outbound_leg_connector,
        {Vxpipe.CallEngine.TestOutboundLegConnector, self()}
      )

    runtime = %Runtime{plan: plan, startup_options: options}
    deadline = System.monotonic_time(:millisecond) + 2_000

    task =
      Task.async(fn -> HumanDestinationPreparer.prepare(request, runtime, staff, deadline) end)

    assert_receive {:test_tts_transport_started, transport, _}, 1_000
    assert [{pid, _}] = supervisors(request)
    monitor = Process.monitor(pid)
    Vxpipe.CallEngine.TestTextToSpeechTransport.disconnect(transport, :test_disconnect)
    assert {:error, :destination_text_to_speech_unavailable} = Task.await(task)
    assert_receive {:DOWN, ^monitor, :process, ^pid, _}
    refute_received {:test_outbound_leg_connect, _, _, _}

    assert is_nil(
             ParticipantCapabilitySupervisor.whereis_text_to_speech(
               request.tenant_id,
               request.room_id,
               staff.participant_id
             )
           )
  end

  test "a dial failure stops an already prepared destination voice" do
    plan = compile_plan()
    destination = Map.fetch!(plan.participants, "human-support")
    incarnation = unique_id("rinc-dial-fail")
    participants = start_room_supervisors(incarnation)

    request = %{request(plan, destination) | incarnation_id: incarnation}

    failing_connector =
      {Vxpipe.CallEngine.TestOutboundLegConnector, %{observer: self(), result: :failed}}

    runtime = %Runtime{
      plan: plan,
      startup_options:
        startup_options()
        |> Keyword.put(:owner, self())
        |> Keyword.put(:outbound_leg_connector, failing_connector)
    }

    assert {:error, :destination_connection_unavailable} =
             HumanDestinationPreparer.prepare(
               request,
               runtime,
               destination,
               System.monotonic_time(:millisecond) + 2_000
             )

    assert_receive {:test_tts_transport_started, _pid, _conn}, 2_000
    assert_receive {:test_outbound_leg_connect, _, _, _}, 2_000
    assert DynamicSupervisor.which_children(participants) == []

    assert ParticipantCapabilitySupervisor.whereis_text_to_speech(
             request.tenant_id,
             request.room_id,
             destination.participant_id
           ) ==
             nil
  end

  test "cancellation while dial is pending stops the voice and a later retry succeeds" do
    plan = compile_plan()
    destination = Map.fetch!(plan.participants, "human-support")
    incarnation = unique_id("rinc-cancel")
    start_room_supervisors(incarnation)

    request = %{
      request(plan, destination)
      | incarnation_id: incarnation,
        destination_generation: Vxpipe.CallEngine.ParticipantSupervisor.new_generation()
    }

    blocking_connector =
      {Vxpipe.CallEngine.TestOutboundLegConnector, %{observer: self(), block?: true}}

    runtime = %Runtime{
      plan: plan,
      startup_options:
        startup_options()
        |> Keyword.put(:owner, self())
        |> Keyword.put(:outbound_leg_connector, blocking_connector)
    }

    deadline = System.monotonic_time(:millisecond) + 5_000

    task =
      Task.async(fn ->
        HumanDestinationPreparer.prepare(request, runtime, destination, deadline)
      end)

    assert_receive {:test_tts_transport_started, _pid, _conn}, 2_000
    assert_receive {:test_outbound_leg_connect, connector_task, _, _}, 2_000

    assert [{pid, _}] = supervisors(request)
    monitor = Process.monitor(pid)

    # Simulate room cancellation while the dial is still pending: the voice is
    # already a participant child but its pid has not reached the room.
    :ok = Cleanup.discard_destination(request)
    assert_receive {:DOWN, ^monitor, :process, ^pid, _}

    assert ParticipantCapabilitySupervisor.whereis_text_to_speech(
             request.tenant_id,
             request.room_id,
             destination.participant_id
           ) ==
             nil

    send(connector_task, :release_test_dial)
    Task.shutdown(task, :brutal_kill)

    working_connector = {Vxpipe.CallEngine.TestOutboundLegConnector, self()}

    retry_runtime = %Runtime{
      plan: plan,
      startup_options:
        startup_options()
        |> Keyword.put(:owner, self())
        |> Keyword.put(:outbound_leg_connector, working_connector)
    }

    # A retry is a new attempt with its own reserved generation.
    retry_request = %{
      request
      | destination_generation: Vxpipe.CallEngine.ParticipantSupervisor.new_generation()
    }

    assert {:ok, preparation} =
             HumanDestinationPreparer.prepare(
               retry_request,
               retry_runtime,
               destination,
               System.monotonic_time(:millisecond) + 2_000
             )

    assert preparation.destination.participant.flow_key == "human-support"
    assert preparation.outbound_leg
    assert preparation.text_to_speech
    assert preparation.text_to_speech.participant_id == destination.participant_id

    assert [{retry_pid, _}] = supervisors(request)
    refute is_pid(preparation.participant.participant_supervisor)
    assert GenServer.whereis(preparation.participant.participant_supervisor) == retry_pid
    voice = preparation.text_to_speech.pid

    assert voice ==
             Vxpipe.CallEngine.ProcessNames.whereis(
               {:speech, request.tenant_id, request.room_id, destination.participant_id, :tts}
             )

    tree = Vxpipe.CallEngine.Capability.TextToSpeech.Tree.parent(voice)
    Vxpipe.CallEngine.SpeechOwnership.assert_owned(retry_pid, tree)
    voice_monitor = Process.monitor(voice)
    # Both names are occupied. Participant preparation must fail before voice startup.
    assert {:error, :destination_participant_unavailable} =
             HumanDestinationPreparer.prepare(request, retry_runtime, destination, deadline)

    assert [{^retry_pid, _}] = supervisors(request)
    retry_monitor = Process.monitor(retry_pid)

    state =
      struct(Vxpipe.CallEngine.RoomAuthority.State, snapshot: %{incarnation_id: incarnation})

    # The first attempt's late discard cannot reach the retry's participant.
    :ok = Cleanup.discard_destination(request)
    refute_received {:DOWN, ^retry_monitor, :process, ^retry_pid, _}
    :ok = Cleanup.discard_destination(retry_request)
    assert_receive {:DOWN, ^voice_monitor, :process, ^voice, _}
    :ok = Cleanup.discard(preparation, state)
    assert_receive {:DOWN, ^retry_monitor, :process, ^retry_pid, _}
  end

  test "a delayed destination discard stops only the attempt's own participant generation" do
    plan = compile_plan()
    staff = Map.fetch!(plan.participants, "human-support")
    incarnation = unique_id("rinc-discard-generation")
    start_room_supervisors(incarnation)
    generation = Vxpipe.CallEngine.ParticipantSupervisor.new_generation()

    attempt = %{
      request(plan, staff)
      | incarnation_id: incarnation,
        destination_generation: generation
    }

    assert {:ok, command} =
             Vxpipe.CallEngine.Command.JoinParticipant.new(
               tenant_id: attempt.tenant_id,
               actor_id: "actor-test",
               room_id: attempt.room_id,
               participant_id: attempt.destination_participant_id,
               role: :human,
               deadline: DateTime.add(DateTime.utc_now(), 5, :second)
             )

    # The attempt's worker never published a handle. Another attempt took the ID.
    assert {:ok, other, _} = RoomParticipantSupervisor.start_participant(incarnation, command)

    other_pid = GenServer.whereis(other)
    other_monitor = Process.monitor(other_pid)
    :ok = Cleanup.discard_destination(attempt)
    refute_received {:DOWN, ^other_monitor, :process, ^other_pid, _}
    assert GenServer.whereis(other) == other_pid
    assert :ok = RoomParticipantSupervisor.stop_participant(incarnation, other)
    assert_receive {:DOWN, ^other_monitor, :process, ^other_pid, :shutdown}

    # The attempt's own generation is stopped, including when it published no handle.
    assert {:ok, own, _} =
             RoomParticipantSupervisor.start_participant(incarnation, command,
               generation: generation
             )

    own_pid = GenServer.whereis(own)
    own_monitor = Process.monitor(own_pid)
    :ok = Cleanup.discard_destination(attempt)
    assert_receive {:DOWN, ^own_monitor, :process, ^own_pid, :shutdown}
  end

  defp start_room_supervisors(incarnation) do
    participants = start_supervised!({RoomParticipantSupervisor, incarnation_id: incarnation})
    start_supervised!({RoomCapabilitySupervisor, incarnation_id: incarnation})
    participants
  end

  defp supervisors(request) do
    Registry.lookup(
      RoomRegistry,
      {:participant_supervisor, request.tenant_id, request.room_id,
       request.destination_participant_id}
    )
  end

  defp compile_plan do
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
                 call_variables: %{sections: %{}},
                 participants: %{
                   "caller" => %{
                     type: "human",
                     connection: %{service: "web", mode: "receive", admission: "start_call"}
                   },
                   "reception" => %{
                     type: "agent",
                     prompt: "Route callers.",
                     capabilities: %{
                       model_inference: %{provider: "fixture", model: "test:scripted"},
                       text_to_speech: %{
                         provider: "deepgram",
                         model: "flux-test-voice",
                         options: %{encoding: "linear16", sample_rate: 48_000}
                       }
                     },
                     tools: %{},
                     transfers: ["human-support"]
                   },
                   "human-support" => %{
                     type: "human",
                     description: "Support",
                     connection: %{
                       service: "primary-phone",
                       mode: "dial",
                       number: "+15550001001",
                       caller_id: %{type: "number", number: "+15550001201"}
                     },
                     transfer_notice: "Thanks."
                   }
                 },
                 transfer_policy: %{attempt_timeout_ms: 5_000},
                 limits: %{max_duration_ms: 60_000}
               },
               resource_id: "prep-flow",
               revision: 1
             )

    assert {:ok, invocation} =
             CallInvocation.new(
               %{flow: %{id: "prep-flow", revision: 1}, transport: %{type: "web"}},
               tenant_id: unique_id("tenant-prep"),
               actor_id: "actor-prep",
               call_id: unique_id("call"),
               room_id: unique_id("room")
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})
    plan
  end

  defp startup_options do
    settings = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    [
      owner: self(),
      credential_source: Keyword.get(settings, :credential_source),
      agent_runtime: Keyword.fetch!(settings, :agent_runtime),
      speech_to_text: [
        providers: %{
          FluxSession => [
            enabled: true,
            wire_module: Vxpipe.CallEngine.TestSpeechToTextTransport,
            wire_options: [observer: self()],
            media_ingress: [
              maximum_frames: 50,
              maximum_bytes: 262_144,
              maximum_age_ms: 2_000,
              maximum_consecutive_overflows: 5
            ]
          ]
        }
      ],
      text_to_speech: [
        providers: %{
          TTSFluxSession => [
            enabled: true,
            wire_module: Vxpipe.CallEngine.TestTextToSpeechTransport,
            wire_options: [observer: self(), ready_on_start: true],
            maximum_requests: 4
          ]
        }
      ]
    ]
  end

  defp request(plan, destination) do
    source = Map.fetch!(plan.participants, "reception")
    caller = Map.fetch!(plan.participants, "caller")

    %Request{
      tenant_id: plan.tenant_id,
      room_id: plan.room_id,
      incarnation_id: "not-started",
      source_flow_key: source.flow_key,
      source_participant_id: source.participant_id,
      source_activation_id: source.activation_id,
      source_capability: self(),
      caller_participant_id: caller.participant_id,
      connection_id: "not-attached",
      command_id: "command-prep",
      correlation_id: "turn-prep",
      tool_call_id: "transfer-prep",
      destination_flow_key: destination.flow_key,
      destination_participant_id: destination.participant_id,
      reason: "Help."
    }
  end

  defp unique_id(prefix), do: "#{prefix}-#{System.unique_integer([:positive, :monotonic])}"
end
