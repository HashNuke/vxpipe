defmodule Vxpipe.Gateway.Telephony.MediaSessionTest do
  use ExUnit.Case, async: false

  alias Membrane.Opus.Encoder.Native
  alias Vxpipe.CallEngine
  alias Vxpipe.CallEngine.ConnectionAttachment

  alias Vxpipe.CallEngine.{
    FlowDefinition,
    CallInvocation,
    FlowDefinitionCompiler
  }

  alias Vxpipe.CallEngine.Media.AudioOutputFrame
  alias Vxpipe.CallEngine.Telephony.{Event, MediaPacket, Submission}
  alias Vxpipe.Calls.{PreparedCall, TelephonyAdmissionClaim}
  alias Vxpipe.Gateway.CallAdmission
  alias Vxpipe.Gateway.Media.{AudioOutput, OutputArbiter, RoomAudioEgress}

  alias Vxpipe.Gateway.Telephony.{
    IncomingLegActivationResult,
    MediaBinding,
    MediaSession,
    MediaSupervisor
  }

  @application_voip 2_048
  @automatic_bitrate -1_000
  @signal_voice 3_001

  for provider <- [:telnyx, :twilio] do
    test "#{provider} forwards caller stream DTMF only for the selected source" do
      provider = unquote(provider)
      plan = compile_plan()
      caller = Map.fetch!(plan.participants, plan.entry_caller).participant_id
      {:ok, room} = CallEngine.TestCallStartup.start_call_raw(plan)
      :ok = Vxpipe.Gateway.TestKeypadObserver.install(plan)
      binding = %{binding(plan, room.incarnation_id, caller, self()) | provider: provider}
      activation = activation(binding)
      claim = %{claim(plan, room.incarnation_id, caller) | provider: provider}

      event = %{
        media_started_event(binding, "stream")
        | kind: :dtmf,
          provider: provider,
          digit: "#",
          provider_event_id: "stream:3"
      }

      dispatch = fn claim, event ->
        CallAdmission.handle_live_event([], claim, activation, self(), event)
      end

      if provider == :telnyx do
        assert :ok =
                 dispatch.(claim, %{event | stream_id: nil, provider_event_id: "webhook-copy"})
      end

      assert :ok = dispatch.(put_in(claim.call.plan.dtmf_source, :other), event)
      refute_received {:keypad_input, _}
      assert :ok = dispatch.(claim, event)

      assert_receive {:keypad_input,
                      %{
                        participant_id: ^caller,
                        key: "#",
                        source: :media_stream,
                        event_id: "stream:3"
                      }}

      legacy_claim = put_in(claim.call.plan, Map.delete(plan, :dtmf_source))
      assert :ok = dispatch.(legacy_claim, %{event | provider_event_id: "stream:4"})
      assert_receive {:keypad_input, %{event_id: "stream:4"}}

      assert :ok = CallEngine.end_call(plan.tenant_id, plan.room_id, room.incarnation_id)
      assert :ok = dispatch.(claim, event)
    end
  end

  test "attaches one supervised Telnyx media session and ends it with the exact socket" do
    plan = compile_plan()
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    assistant = Map.fetch!(plan.participants, plan.entry_receiver)
    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan)

    leg =
      start_supervised!(
        {Task, fn -> receive do: (:stop -> :ok) end},
        id: :telephony_media_test_leg
      )

    binding = binding(plan, room.incarnation_id, caller.participant_id, leg)
    socket = socket(self(), binding)
    claim = claim(plan, room.incarnation_id, caller.participant_id)
    root = start_supervised!({MediaSupervisor, name: nil})

    assert :ok =
             CallAdmission.handle_live_event(
               [telephony_media_supervisor: root],
               claim,
               activation(binding),
               socket,
               media_started_event(binding, "stream-1")
             )

    Vxpipe.CallEngine.TestCallStartup.await_open(plan)
    assert {:ok, snapshot} = MediaSupervisor.snapshot(binding.client_state_leg_id)
    connection = snapshot.connection
    assert is_pid(snapshot.audio_output)
    assert is_pid(snapshot.room_audio_ingress)
    assert is_pid(snapshot.room_audio_egress)
    assert {:ok, private_output, :ready} = OutputArbiter.readiness(snapshot.audio_output)
    assert private_output.scope == {:participant, caller.participant_id}
    assert {:ok, _room_output, :ready} = RoomAudioEgress.readiness(snapshot.room_audio_egress)

    assert {:ok, [media_connection, input, transport]} =
             Vxpipe.Gateway.Telephony.MediaSession.readiness_resources(
               binding.client_state_leg_id,
               input?: true
             )

    assert transport.instance == socket
    assert input.kind == :media_input

    identity = %{
      tenant_id: plan.tenant_id,
      room_id: plan.room_id,
      incarnation_id: room.incarnation_id,
      participant_id: caller.participant_id,
      connection_id: binding.client_state_leg_id
    }

    policy =
      room.incarnation_id
      |> Vxpipe.CallEngine.MediaPolicy.Authority.whereis()
      |> Vxpipe.CallEngine.MediaPolicy.Authority.snapshot()

    assert {:ok, graph} =
             Vxpipe.CallEngine.Media.ConnectionReadiness.prepare(
               media_connection.instance,
               identity,
               policy,
               audio_input?: true,
               room_output?: true
             )

    assert MapSet.new(graph, & &1.kind) ==
             MapSet.new([
               :media_connection,
               :media_input,
               :phone_transport,
               :private_output,
               :audio_output,
               :room_audio_ingress,
               :audio_input,
               :room_audio_egress,
               :audio_subscription,
               :room_output_binding
             ])

    collector =
      start_supervised!(
        {Vxpipe.CallEngine.Readiness.Collector,
         owner: self(),
         incarnation_id: room.incarnation_id,
         attempt_id: "phone-media",
         resources: graph,
         deadline_ms: System.monotonic_time(:millisecond) + 5_000}
      )

    assert_receive {:vxpipe_readiness_changed, ^collector, %{status: :ready}}, 2_000

    assert {:ok, media_track} =
             Vxpipe.Gateway.Telephony.MediaSession.input_track(binding.client_state_leg_id)

    assert media_track == %{track_id: "stream-1", codec: :opus, sample_rate: 16_000, channels: 1}

    assert {:ok, preparation} =
             Vxpipe.CallEngine.Media.ConnectionReadiness.prepare_graph(
               media_connection.instance,
               identity,
               policy,
               audio_input?: true,
               room_output?: true
             )

    assert preparation.resources == graph
    assert preparation.input_track == media_track
    assert preparation.identity == identity

    # Observe the synthetic turn after the Entry cue has finished on the socket.
    send(socket, {:test_observe_output, self()})
    assert_receive {:observing_output, ^socket}
    generation = :sys.get_state(snapshot.audio_output).generation

    assert :ok =
             AudioOutput.push(
               snapshot.audio_output,
               output_frame(binding, assistant.participant_id, self(), generation)
             )

    assert :ok = AudioOutput.finish(snapshot.audio_output, "turn-phone", self())
    assert_receive {:test_telnyx_socket_send, message}, 2_000
    assert %{"event" => "media"} = JSON.decode!(message)
    assert_receive {:vxpipe_audio_playback, _output, "turn-phone", :started}, 2_000
    assert_receive {:vxpipe_audio_playback, _output, "turn-phone", {:completed, 20}}, 2_000

    assert :ok =
             CallAdmission.handle_live_event(
               [],
               claim,
               activation(binding),
               socket,
               media_event(binding, "stream-1")
             )

    assert {:error, :wrong_media_source} =
             CallAdmission.handle_live_event(
               [],
               claim,
               activation(binding),
               self(),
               media_event(binding, "stream-1")
             )

    assert {:ok, ^media_connection, :ready} =
             Vxpipe.Gateway.Telephony.MediaSession.readiness(binding.client_state_leg_id)

    assert {:ok, ^graph} =
             Vxpipe.CallEngine.Media.ConnectionReadiness.prepare(
               media_connection.instance,
               identity,
               policy,
               audio_input?: true,
               room_output?: true
             )

    send(socket, {:test_stream, "wrong-stream", self()})
    assert_receive :test_stream_changed

    assert {:ok, _resource, :failed} =
             Vxpipe.Gateway.Telephony.MediaSession.readiness(binding.client_state_leg_id)

    assert {:error, :unavailable} =
             Vxpipe.Gateway.Telephony.MediaSession.input_track(binding.client_state_leg_id)

    monitor = Process.monitor(connection)
    send(socket, :stop)
    assert_receive {:DOWN, ^monitor, :process, ^connection, :shutdown}, 2_000

    assert {:error, :media_session_not_found} =
             MediaSupervisor.snapshot(binding.client_state_leg_id)
  end

  test "ends the supervised media session when its room ends" do
    plan = compile_plan()
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan)

    leg =
      start_supervised!(
        {Task, fn -> receive do: (:stop -> :ok) end},
        id: :telephony_room_end_test_leg
      )

    binding = binding(plan, room.incarnation_id, caller.participant_id, leg)
    socket = socket(self(), binding)
    claim = claim(plan, room.incarnation_id, caller.participant_id)
    root = start_supervised!({MediaSupervisor, name: nil})

    assert :ok =
             CallAdmission.handle_live_event(
               [telephony_media_supervisor: root],
               claim,
               activation(binding),
               socket,
               media_started_event(binding, "stream-1")
             )

    assert {:ok, %{connection: connection}} =
             MediaSupervisor.snapshot(binding.client_state_leg_id)

    [{room_authority, _value}] =
      Registry.lookup(Vxpipe.CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})

    monitor = Process.monitor(connection)
    GenServer.stop(room_authority, :shutdown)

    assert_receive {:DOWN, ^monitor, :process, ^connection, :shutdown}, 2_000

    assert {:error, :media_session_not_found} =
             MediaSupervisor.snapshot(binding.client_state_leg_id)
  end

  test "prepares the exact native STS input and opens a room without human STT" do
    application = Vxpipe.CallEngine.Application
    original = Application.fetch_env!(:vxpipe_call_engine, application)

    Application.put_env(
      :vxpipe_call_engine,
      application,
      Keyword.put(
        original,
        :speech_to_speech,
        providers: %{Vxpipe.Providers.MorseCode.STSSession => [enabled: true]}
      )
    )

    on_exit(fn -> Application.put_env(:vxpipe_call_engine, application, original) end)

    plan = compile_plan(sts?: true)
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call(plan)
    leg = start_supervised!({Task, fn -> receive do: (:stop -> :ok) end}, id: :sts_leg)
    binding = binding(plan, room.incarnation_id, caller.participant_id, leg)
    socket = socket(self(), binding)
    claim = claim(plan, room.incarnation_id, caller.participant_id)
    root = start_supervised!({MediaSupervisor, name: nil})

    assert :ok =
             CallAdmission.handle_live_event(
               [telephony_media_supervisor: root],
               claim,
               activation(binding),
               socket,
               media_started_event(binding, "stream-1")
             )

    Vxpipe.CallEngine.TestCallStartup.await_open(plan)
    assert {:ok, snapshot} = MediaSupervisor.snapshot(binding.client_state_leg_id)
    assert snapshot.attachment.media_ingress == nil

    identity = %{
      tenant_id: plan.tenant_id,
      room_id: plan.room_id,
      incarnation_id: room.incarnation_id,
      participant_id: caller.participant_id,
      connection_id: binding.client_state_leg_id
    }

    authority = Vxpipe.CallEngine.MediaPolicy.Authority.whereis(room.incarnation_id)
    policy = Vxpipe.CallEngine.MediaPolicy.Authority.snapshot(authority)

    assert {:ok, connection_resource, :ready} =
             Vxpipe.Gateway.Telephony.MediaSession.readiness(binding.client_state_leg_id)

    connection = connection_resource.instance
    # STS alone must demand an input track even without room input or human STT.
    assert {:ok, graph} =
             Vxpipe.CallEngine.Media.ConnectionReadiness.prepare_graph(
               connection,
               identity,
               policy,
               speech_to_speech?: true
             )

    assert graph.input_track == %{
             track_id: "stream-1",
             codec: :opus,
             sample_rate: 16_000,
             channels: 1
           }

    assert {:ok, %{ingress: ingress}} =
             CallEngine.speech_to_speech_input_configuration(snapshot.attachment)

    assert {:ok, resource, :ready} = Vxpipe.CallEngine.Media.STSIngress.readiness(ingress)
    assert resource in graph.resources
    assert resource.policy_interval == policy.revision
    Vxpipe.CallEngine.TestCallStartup.await_open(plan)

    assert {:ok, native_binding} = GenServer.call(connection, :vxpipe_connection_readiness)

    demand = %{
      audio_input?: false,
      room_output?: false,
      speech_to_text?: false,
      speech_to_speech?: true
    }

    assert {:error, :speech_to_speech_unavailable} =
             Vxpipe.Gateway.Media.ConnectionReadiness.prepare_binding(
               %{
                 native_binding
                 | attachment: %{native_binding.attachment | speech_to_speech_input: nil}
               },
               policy,
               demand
             )

    assert {:error, :policy_not_prepared} =
             Vxpipe.Gateway.Media.ConnectionReadiness.prepare_binding(
               native_binding,
               %{policy | revision: policy.revision + 1},
               demand
             )
  end

  test "drops stale-epoch media without attempting delivery" do
    active_epoch = make_ref()
    stale_epoch = make_ref()

    event = %Event{
      kind: :media,
      provider: :telnyx,
      provider_call_control_id: "call-control-1",
      stream_id: "stream-1",
      media: %MediaPacket{
        codec: :opus,
        sample_rate: 16_000,
        channels: 1,
        sequence_number: 1,
        timestamp: 0,
        payload: <<1, 2, 3>>,
        source_epoch: stale_epoch
      }
    }

    held_state = %{socket_owner: self(), stream_id: "stream-1", source_gate: {:held, stale_epoch}}

    assert {:reply, :ok, ^held_state} =
             MediaSession.handle_call({:event, self(), event}, self(), held_state)

    active_state = %{
      socket_owner: self(),
      stream_id: "stream-1",
      source_gate: {:active, active_epoch}
    }

    assert {:reply, :ok, ^active_state} =
             MediaSession.handle_call({:event, self(), event}, self(), active_state)
  end

  test "authorizes, forwards and settles a room source hold then arm" do
    room = self()
    token = make_ref()
    deadline_ms = System.monotonic_time(:millisecond) + 5_000
    monitor = make_ref()

    state = %{
      socket_owner: self(),
      attachment: %ConnectionAttachment{
        admission: :main,
        room_monitor: monitor,
        media_ingress: nil,
        room_authority: room
      },
      source_gate: nil,
      source_request: nil
    }

    from = {self(), make_ref()}

    assert {:noreply, holding_state} =
             MediaSession.handle_call(
               {:vxpipe_sts_source_hold,
                %{attachment: monitor, token: token, deadline_ms: deadline_ms}},
               from,
               state
             )

    assert_receive {:vxpipe_sts_source_hold,
                    %{reply_to: reply_to, token: ^token, deadline_ms: ^deadline_ms}}

    assert reply_to == self()
    assert holding_state.source_gate == {:held, nil}

    old_epoch = make_ref()
    held_epoch = make_ref()

    assert {:noreply, held_state} =
             MediaSession.handle_info(
               {:vxpipe_sts_source_hold_ack, token,
                {:ok, %{socket: self(), old_epoch: old_epoch, held_epoch: held_epoch}}},
               holding_state
             )

    assert_receive {tag, {:ok, receipt}}
    assert tag == elem(from, 1)

    assert receipt == %{
             attachment: monitor,
             token: token,
             receiver: self(),
             old_epoch: old_epoch,
             held_epoch: held_epoch
           }

    assert held_state.source_gate == {:held, old_epoch}
    assert held_state.source_request == nil

    active_epoch = make_ref()

    assert {:noreply, arming_state} =
             MediaSession.handle_call(
               {:vxpipe_sts_source_arm,
                %{
                  attachment: monitor,
                  token: token,
                  receipt: receipt,
                  active_epoch: active_epoch,
                  deadline_ms: deadline_ms
                }},
               from,
               held_state
             )

    assert_receive {:vxpipe_sts_source_arm,
                    %{reply_to: reply_to2, token: ^token, active_epoch: ^active_epoch}}

    assert reply_to2 == self()
    assert arming_state.source_gate == {:held, old_epoch}

    assert {:noreply, armed_state} =
             MediaSession.handle_info(
               {:vxpipe_sts_source_arm_ack, token, {:ok, active_epoch}},
               arming_state
             )

    assert_receive {_tag2, {:ok, ^active_epoch}}
    assert armed_state.source_gate == {:active, active_epoch}
    assert armed_state.source_request == nil
  end

  test "rejects a source hold from a caller that is not the room authority" do
    monitor = make_ref()

    state = %{
      socket_owner: self(),
      attachment: %ConnectionAttachment{
        admission: :main,
        room_monitor: monitor,
        media_ingress: nil,
        room_authority: self()
      },
      source_gate: nil,
      source_request: nil
    }

    scope = %{
      attachment: monitor,
      token: make_ref(),
      deadline_ms: System.monotonic_time(:millisecond) + 1_000
    }

    assert {:reply, {:error, :unauthorized}, ^state} =
             MediaSession.handle_call(
               {:vxpipe_sts_source_hold, scope},
               {make_ref(), make_ref()},
               state
             )
  end

  test "managed media registers its entire root before attachment and waits for root shutdown" do
    c = managed_media_context()
    assert {:ok, connection} = start_managed_media(c)
    assert %{resources: resources} = Vxpipe.Gateway.CallCleanup.snapshot(c.tracker)

    assert %{
             kind: :telephony_media,
             owner: ^connection,
             acknowledgement: :complete,
             root_outcome: :pending
           } = Map.fetch!(resources, connection)

    assert {:ok, _} = Vxpipe.Gateway.CallCleanup.observe(c.tracker)
    monitor = Process.monitor(connection)

    assert :ok =
             CallEngine.end_call(c.binding.tenant_id, c.binding.room_id, c.binding.incarnation_id)

    assert_receive {:DOWN, ^monitor, :process, ^connection, :shutdown}, 2_000
    assert_receive {:call_cleanup_changed, tracker, %{status: :complete}}, 2_000
    assert tracker == c.tracker
  end

  test "managed media rejects missing, sealed and mismatched cleanup ownership" do
    c = managed_media_context()
    different = %{c.cleanup | call_id: "another-call"}
    {:ok, other_tracker} = Vxpipe.Gateway.CallCleanupSupervisor.start_new(different)

    on_exit(fn ->
      DynamicSupervisor.terminate_child(Vxpipe.Gateway.CallCleanupSupervisor, other_tracker)
    end)

    invalid = Map.put(c.binding, :cleanup_binding, different)
    assert {:error, _} = start_managed_media(%{c | binding: invalid})
    assert DynamicSupervisor.which_children(c.supervisor) == []
    assert :ok = Vxpipe.Gateway.CallCleanup.seal(c.tracker)
    assert {:error, _} = start_managed_media(c)
    assert DynamicSupervisor.which_children(c.supervisor) == []

    assert :ok =
             DynamicSupervisor.terminate_child(Vxpipe.Gateway.CallCleanupSupervisor, c.tracker)

    assert {:error, _} = start_managed_media(c)
    assert DynamicSupervisor.which_children(c.supervisor) == []
  end

  test "tracker loss stops the media tree even while its socket remains" do
    c = managed_media_context()
    assert {:ok, connection} = start_managed_media(c)
    monitor = Process.monitor(connection)
    socket_monitor = Process.monitor(c.socket)

    assert :ok =
             DynamicSupervisor.terminate_child(Vxpipe.Gateway.CallCleanupSupervisor, c.tracker)

    assert_receive {:DOWN, ^monitor, :process, ^connection, :shutdown}, 2_000
    refute_received {:DOWN, ^socket_monitor, :process, _, _}
    assert {:error, :not_found} = Vxpipe.Gateway.CallCleanupSupervisor.lookup(c.cleanup)
  end

  test "managed media reuses only the same registered root and exact socket binding" do
    c = managed_media_context()
    assert {:ok, connection} = start_managed_media(c)
    assert {:ok, ^connection} = start_managed_media(c)
    assert {:error, _} = start_managed_media(%{c | socket: self()})
    changed = %{c.binding | provider_call_control_id: "another-control"}
    assert {:error, _} = start_managed_media(%{c | binding: changed})
    assert [{_, ^connection, :supervisor, _}] = DynamicSupervisor.which_children(c.supervisor)
  end

  test "managed media cannot adopt a previously untracked connection" do
    c = managed_media_context()
    unmanaged = Map.put(c.binding, :cleanup_binding, nil)
    assert {:ok, connection} = start_managed_media(%{c | binding: unmanaged})
    assert {:error, _} = start_managed_media(c)
    assert %{resources: resources} = Vxpipe.Gateway.CallCleanup.snapshot(c.tracker)
    refute Map.has_key?(resources, connection)
  end

  defp start_managed_media(c) do
    MediaSupervisor.start_session(c.supervisor, c.claim, c.binding, c.socket, "stream-1")
  end

  defp managed_media_context do
    plan = compile_plan()
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan)
    leg = start_supervised!({Task, fn -> receive do: (:stop -> :ok) end}, id: :managed_leg)
    binding = binding(plan, room.incarnation_id, caller.participant_id, leg)

    cleanup = %{
      tenant_key: plan.tenant_id,
      call_id: plan.call_id,
      room_id: plan.room_id,
      incarnation_id: room.incarnation_id
    }

    {:ok, tracker} = Vxpipe.Gateway.CallCleanupSupervisor.start_new(cleanup)
    binding = Map.put(binding, :cleanup_binding, cleanup)

    on_exit(fn ->
      CallEngine.end_call(plan.tenant_id, plan.room_id, room.incarnation_id)

      case Vxpipe.Gateway.CallCleanupSupervisor.lookup(cleanup) do
        {:ok, owner} ->
          DynamicSupervisor.terminate_child(Vxpipe.Gateway.CallCleanupSupervisor, owner)

        {:error, :not_found} ->
          :ok
      end
    end)

    %{
      binding: binding,
      cleanup: cleanup,
      tracker: tracker,
      socket: socket(self(), binding),
      claim: claim(plan, room.incarnation_id, caller.participant_id),
      supervisor: start_supervised!({MediaSupervisor, name: nil})
    }
  end

  defp compile_plan(options \\ []) do
    flow_input = %{
      schema_version: FlowDefinition.schema_version(),
      wait_sounds: %{call_setup: nil},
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
      limits: %{max_duration_ms: 60_000}
    }

    flow_input =
      if Keyword.get(options, :sts?, false) do
        flow_input
        |> put_in([:defaults, :model_type], "speech_to_speech")
        |> put_in([:defaults, :capabilities], %{
          speech_to_speech: %{provider: "morse", model: "morse"}
        })
        |> put_in(
          [:participants, "assistant", :capabilities],
          %{speech_to_speech: %{provider: "morse", model: "morse", options: %{}}}
        )
      else
        flow_input
      end

    assert {:ok, flow} =
             FlowDefinition.new(flow_input,
               resource_id: unique_id("flow"),
               revision: 1
             )

    assert {:ok, invocation} =
             CallInvocation.new(
               %{
                 flow: %{id: flow.resource_id, revision: 1},
                 initial_variables: %{},
                 transport: %{type: "telephony"}
               },
               tenant_id: unique_id("tenant"),
               actor_id: unique_id("actor"),
               call_id: unique_id("call"),
               room_id: unique_id("room")
             )

    registries = %{
      host_tools: %{}
    }

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, registries)
    plan
  end

  defp claim(plan, incarnation_id, participant_id) do
    %TelephonyAdmissionClaim{
      call: %PreparedCall{
        id: plan.call_id,
        tenant_key: plan.tenant_id,
        flow_id: plan.flow_id,
        flow_revision: plan.flow_revision,
        schema_version: plan.schema_version,
        participant_routes: %{},
        entry_caller: plan.entry_caller,
        entry_receiver: plan.entry_receiver,
        initial_variables: %{},
        plan: plan,
        plan_digest: :crypto.hash(:sha256, :erlang.term_to_binary(plan)),
        state: :running,
        room_id: plan.room_id,
        created_at: DateTime.utc_now(),
        started_at: DateTime.utc_now(),
        ended_at: nil,
        incarnation_id: incarnation_id,
        terminal_reason: nil
      },
      participant_ref: plan.entry_caller,
      participant_id: participant_id,
      provider: :telnyx,
      service: "primary-phone",
      service_id: "10000000-0000-4000-8000-000000000001",
      provider_event_id: "event-incoming-1",
      provider_connection_id: "voice-application-1",
      provider_call_control_id: "call-control-1",
      provider_call_leg_id: "call-leg-1",
      provider_call_session_id: "call-session-1",
      accepted_at: DateTime.utc_now()
    }
  end

  defp binding(plan, incarnation_id, participant_id, leg) do
    %MediaBinding{
      provider: :telnyx,
      service_id: "primary-phone",
      ingress_key: "ingress-primary",
      tenant_id: plan.tenant_id,
      call_id: plan.call_id,
      room_id: plan.room_id,
      incarnation_id: incarnation_id,
      participant_id: participant_id,
      provider_connection_id: "voice-application-1",
      provider_call_control_id: "call-control-1",
      provider_call_leg_id: "call-leg-1",
      provider_call_session_id: "call-session-1",
      client_state_leg_id: unique_id("connection"),
      leg: leg
    }
  end

  defp activation(binding) do
    %IncomingLegActivationResult{
      binding: binding,
      media_url: "wss://voice.example.test/api/telephony/telnyx/media/test",
      submission: %Submission{
        status: :accepted,
        provider_call_control_id: binding.provider_call_control_id,
        provider_call_leg_id: binding.provider_call_leg_id,
        provider_call_session_id: binding.provider_call_session_id
      }
    }
  end

  defp output_frame(binding, speaking_participant_id, reply_to, generation) do
    %AudioOutputFrame{
      output_generation: generation,
      tenant_id: binding.tenant_id,
      room_id: binding.room_id,
      incarnation_id: binding.incarnation_id,
      participant_id: speaking_participant_id,
      connection_id: binding.client_state_leg_id,
      command_id: "command-phone",
      correlation_id: "turn-phone",
      codec: :linear16,
      sample_rate: 16_000,
      channels: 1,
      byte_order: :little,
      payload: :binary.copy(<<1_000::little-signed-16>>, 320),
      reply_to: reply_to
    }
  end

  defp media_event(binding, stream_id) do
    packet = encode(:binary.copy(<<1_000::little-signed-16>>, 320))

    %Event{
      kind: :media,
      provider: :telnyx,
      provider_event_id: "#{stream_id}:2",
      provider_connection_id: binding.provider_connection_id,
      provider_call_control_id: binding.provider_call_control_id,
      provider_call_leg_id: binding.provider_call_leg_id,
      provider_call_session_id: binding.provider_call_session_id,
      stream_id: stream_id,
      sequence_number: 1,
      media: %MediaPacket{
        codec: :opus,
        sample_rate: 16_000,
        channels: 1,
        sequence_number: 1,
        timestamp: 0,
        payload: packet
      }
    }
  end

  defp media_started_event(binding, stream_id) do
    %Event{
      kind: :media_started,
      provider: :telnyx,
      provider_connection_id: binding.provider_connection_id,
      provider_call_control_id: binding.provider_call_control_id,
      provider_call_leg_id: binding.provider_call_leg_id,
      provider_call_session_id: binding.provider_call_session_id,
      stream_id: stream_id
    }
  end

  defp encode(pcm) do
    encoder = Native.create(16_000, 1, @application_voip, @automatic_bitrate, @signal_voice)
    assert {:ok, packet} = Native.encode_packet(encoder, pcm, 320)
    packet
  end

  defp socket(observer, binding) do
    start_supervised!(
      {Task,
       fn ->
         state = %{
           binding: binding,
           stream_id: "stream-1",
           readiness_resource: Vxpipe.Gateway.Telephony.TransportReadiness.new(binding),
           source_epoch: make_ref(),
           source_gate: nil
         }

         socket_loop(observer, state)
       end}
    )
  end

  defp socket_loop(observer, state) do
    receive do
      {:test_observe_output, pid} ->
        send(pid, {:observing_output, self()})
        socket_loop(observer, Map.put(state, :observe_output?, true))

      {:vxpipe_playback_command, "stream-1", action, receiver, request} ->
        alias Vxpipe.Gateway.Telephony.PlaybackMarks

        {:ok, frames, marks} =
          PlaybackMarks.command(%PlaybackMarks{}, :telnyx, "stream-1", action, receiver, request)

        Enum.each(frames, fn {:text, message} ->
          case JSON.decode!(message) do
            %{"event" => "mark", "mark" => %{"name" => name}} ->
              PlaybackMarks.acknowledge(marks, name)

            %{"event" => "clear"} ->
              :ok
          end
        end)

        socket_loop(observer, state)

      {:vxpipe_telnyx_socket_send, message} ->
        if state[:observe_output?], do: send(observer, {:test_telnyx_socket_send, message})
        socket_loop(observer, state)

      {:vxpipe_phone_readiness, receiver, reference} ->
        Vxpipe.Gateway.Telephony.TransportReadiness.reply(state, receiver, reference)
        socket_loop(observer, state)

      {:vxpipe_sts_source_hold, scope} ->
        send(observer, {:test_source_hold, scope})
        socket_loop(observer, handle_source_hold(scope, state))

      {:vxpipe_sts_source_arm, scope} ->
        send(observer, {:test_source_arm, scope})
        socket_loop(observer, handle_source_arm(scope, state))

      {:test_stream, stream, sender} ->
        send(sender, :test_stream_changed)
        socket_loop(observer, %{state | stream_id: stream})

      :stop ->
        :ok
    end
  end

  defp handle_source_hold(scope, state) do
    case Vxpipe.Gateway.Telephony.SourceEpoch.hold(state.source_epoch, state.source_gate, scope) do
      {:ok, receipt, epoch, gate} ->
        Vxpipe.Gateway.Telephony.SourceEpoch.reply(
          scope,
          :vxpipe_sts_source_hold_ack,
          {:ok, receipt}
        )

        %{state | source_epoch: epoch, source_gate: gate}

      {:error, reason} ->
        Vxpipe.Gateway.Telephony.SourceEpoch.reply(
          scope,
          :vxpipe_sts_source_hold_ack,
          {:error, reason}
        )

        state
    end
  end

  defp handle_source_arm(scope, state) do
    case Vxpipe.Gateway.Telephony.SourceEpoch.arm(state.source_epoch, state.source_gate, scope) do
      {:ok, epoch, gate} ->
        Vxpipe.Gateway.Telephony.SourceEpoch.reply(
          scope,
          :vxpipe_sts_source_arm_ack,
          {:ok, epoch}
        )

        %{state | source_epoch: epoch, source_gate: gate}

      {:error, reason} ->
        Vxpipe.Gateway.Telephony.SourceEpoch.reply(
          scope,
          :vxpipe_sts_source_arm_ack,
          {:error, reason}
        )

        state
    end
  end

  defp unique_id(prefix), do: "#{prefix}-#{System.unique_integer([:positive, :monotonic])}"
end
