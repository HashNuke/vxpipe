defmodule Vxpipe.Gateway.Telephony.TelnyxCallHarnessTest do
  use ExUnit.Case, async: false

  alias Vxpipe.AgentRuntime.TestDialogue
  alias Vxpipe.AgentRuntime.{ModelResponse, ToolCall}

  alias Vxpipe.CallEngine.{
    TestSelectiveAgentRuntimeModelProvider,
    TestSpeechToTextTransport,
    TestTextToSpeechTransport
  }

  alias Vxpipe.Gateway.TestTelephonySocket

  alias Vxpipe.Gateway.Telephony.{
    CallIngress,
    LegSupervisor,
    MediaAdmission,
    MediaSupervisor
  }

  alias Vxpipe.Providers.Telnyx.{ClientState, TelephonyMediaSocket}

  alias Vxpipe.Gateway.{
    TelnyxCallScenario,
    TestSIPCarrier,
    TelnyxFixture,
    TelephonyHarnessBackend
  }

  @incoming_leg_id "leg-inbound-harness"
  @outgoing_leg_id "leg-outbound-harness"
  @received_at DateTime.to_unix(~U[2026-09-11 15:00:05Z])

  setup context do
    original = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    on_exit(fn ->
      Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, original)
    end)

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
          wire_options: [observer: self()],
          maximum_requests: 2
        ]
      }
    ]

    speech_to_text = [
      providers: %{
        Vxpipe.Providers.ElevenLabs.STTSession => [
          enabled: true,
          wire_module: Vxpipe.CallEngine.TestElevenLabsScribeTransport,
          wire_options: [observer: self()]
        ],
        Vxpipe.Providers.Deepgram.STTSession => [
          enabled: true,
          wire_module: TestSpeechToTextTransport,
          wire_options: [observer: self()],
          media_ingress: [
            maximum_frames: 8,
            maximum_bytes: 1_024,
            maximum_age_ms: 1_000,
            maximum_consecutive_overflows: 2
          ]
        ]
      }
    ]

    Application.put_env(
      :vxpipe_call_engine,
      Vxpipe.CallEngine.Application,
      original
      |> Keyword.put(:agent_runtime, agent_runtime)
      |> Keyword.put(:speech_to_text, speech_to_text)
      |> Keyword.put(:text_to_speech, text_to_speech)
    )

    {public_key, private_key} = :crypto.generate_key(:eddsa, :ed25519)
    admission = start_supervised!({MediaAdmission, name: nil})

    scenario_options =
      if outcome = context[:initial_outcome] do
        configured = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

        Application.put_env(
          :vxpipe_call_engine,
          Vxpipe.CallEngine.Application,
          Keyword.put(configured, :call_lifecycle,
            readiness_timeout_ms: 30_000,
            idle_timeout_ms: 15_000,
            timer: {Vxpipe.CallEngine.TestCallLifecycleTimer, observer: self()}
          )
        )

        [
          outbound_number: Map.get(context, :outbound_number, "+15550001000"),
          staff_caller_id: Map.get(context, :staff_caller_id, %{type: "incoming_number"}),
          caller_vad: context[:caller_vad] == true,
          background_tool: context[:background_tool] == true,
          caller_stt: if(context[:caller_recovery], do: :scribe, else: :default),
          recognition_options: context[:recognition_options] || %{},
          call_settings: context[:call_settings] || %{},
          command_mode: context[:command_mode] || "observer",
          transfer_policy:
            if(context[:recovery_transfer],
              do: %{recovery_destination: "human-support"},
              else: %{}
            ),
          model: if(outcome == :model, do: "test:blocked-unavailable", else: "test:blocked"),
          wait_sounds: if(outcome in [:max_duration, :disconnected], do: nil, else: %{})
        ]
      else
        if mode = context[:transfer_wait_mode],
          do: Vxpipe.Gateway.PhoneHandoffAssertions.scenario_options(mode),
          else: []
      end

    scenario =
      TelnyxCallScenario.build(
        self(),
        public_key,
        admission,
        @incoming_leg_id,
        @outgoing_leg_id,
        scenario_options
      )

    runtime_options =
      if context[:managed_transfer] do
        repository =
          start_supervised!(
            {Vxpipe.Gateway.TestManagedIncomingBackend, claim: scenario.claim, observer: self()}
          )

        Keyword.merge(scenario.runtime_options,
          managed_cleanup: true,
          call_repository: {Vxpipe.Gateway.TestManagedIncomingBackend, repository},
          usage_repository: {Vxpipe.Gateway.TestFinalUsageRepository, {self(), &{:ok, &1}}},
          publication_enabled: false
        )
      else
        scenario.runtime_options
      end

    backend =
      start_supervised!(
        {TelephonyHarnessBackend, claim: scenario.claim, runtime_options: runtime_options}
      )

    endpoint =
      Vxpipe.Gateway.TestTelephonyServiceRepository.endpoint(
        telephony: [
          enabled: true,
          clock: fn -> @received_at end,
          handler: {CallIngress, backend: TelephonyHarnessBackend.backend(backend)},
          media_admission: admission,
          services: [scenario.service_options],
          service_availability: fn -> TelephonyHarnessBackend.available?(backend) end
        ]
      )

    on_exit(fn ->
      stop_room(scenario.plan.tenant_id, scenario.plan.room_id)

      LegSupervisor.stop(
        Vxpipe.Gateway.TestTelephonyServiceRepository.configured(scenario.service_options).identity,
        "inbound-call-leg"
      )

      LegSupervisor.stop_outgoing(@outgoing_leg_id)
      LegSupervisor.stop_outgoing("peer-" <> @incoming_leg_id)

      # Every case reuses these connection IDs. A media supervisor can still
      # be stopping its pipelines after its session and carrier leg have exited.
      for id <- [@incoming_leg_id, @outgoing_leg_id, "peer-" <> @incoming_leg_id],
          {tree, _} <-
            Registry.lookup(Vxpipe.Gateway.Media.Registry, {:telephony_media_connection, id}) do
        DynamicSupervisor.terminate_child(MediaSupervisor, tree)
      end

      await_carrier_leg_release(System.monotonic_time(:millisecond) + 2_000)
    end)

    %{
      backend: backend,
      endpoint: endpoint,
      plan: scenario.plan,
      service_identity:
        Vxpipe.Gateway.TestTelephonyServiceRepository.configured(scenario.service_options).identity,
      private_key: private_key
    }
  end

  @tag :integration
  test "SIPp reaches the incoming room through a proxy and receives the platform hangup tool BYE" do
    {speech, client, _, _, _} = start_sip_room()
    TestSpeechToTextTransport.deliver(speech, turn_message("StartOfTurn", 1, "Goodbye."))
    TestSpeechToTextTransport.deliver(speech, turn_message("EndOfTurn", 2, "Goodbye.", "model"))
    assert_receive {:test_agent_runtime_stream, provider, _}, 3000
    {:ok, tool} = ToolCall.new(id: "finish", name: "end_call", arguments: %{})
    {:ok, response} = ModelResponse.new(text: "", tool_calls: [tool])
    send(provider, {:test_agent_runtime_response, {:ok, response}})
    assert {_, 0} = Task.await(client, 12000)
  end

  @tag :integration
  test "the agent transfers a SIP caller to a phone after the private briefing and press 1" do
    assert_sip_transfer(nil)
  end

  @tag :live_sip_room
  @tag capture_log: [level: :warning]
  @tag timeout: 45_000
  test "encrypted Telnyx caller transfers through a room to a controlled local staff phone" do
    TestSIPCarrier.with_room_call(&assert_sip_transfer/1)
  end

  defp assert_sip_transfer(carrier) do
    alias Sipper.Message
    alias Vxpipe.Gateway.Telephony.SIP.SDP
    {client, phone, plan, backend, briefing, ip, port, invite} = begin_sip_transfer(carrier)
    caller = Map.fetch!(plan.participants, "caller")
    staff = Map.fetch!(plan.participants, "human-support")
    refute caller.telephony_service.service_id == staff.telephony_service.service_id
    {:ok, peer} = :inet.port(phone)
    {:ok, media} = :gen_udp.open(0, [:binary, ip: ip, active: false])
    {:ok, remote} = :inet.port(media)

    response =
      Message.response(invite, 200, "OK")
      |> Message.put("To", Message.get(invite, "To") <> ";tag=staff")
      |> Message.put("Contact", "<sip:staff@127.0.0.1:#{peer}>")
      |> Message.set_body(SDP.description(ip, remote, 101), "application/sdp")

    :ok = :gen_udp.send(phone, ip, port, Message.encode(response))
    assert {:ok, {^ip, _, ack}} = :gen_udp.recv(phone, 0, 2000)
    assert %{method: "ACK"} = Message.parse!(ack)
    await_transfer_preparation(plan, System.monotonic_time(:millisecond) + 2000)
    assert_receive {:test_tts_control, ^briefing, _}, 3000
    finish_private_briefing(briefing)
    assert {:ok, {^ip, local, _}} = :gen_udp.recv(media, 0, 2000)
    assert {:ok, _} = await_transfer_state(:acceptance_ready)

    digit =
      ExRTP.Packet.new(<<1, 128, 0, 160>>,
        payload_type: 101,
        ssrc: 456,
        timestamp: 640,
        sequence_number: 4
      )

    :ok = :gen_udp.send(media, ip, local, ExRTP.Packet.encode(digit))
    assert {:ok, _} = await_transfer_state(:main)
    assert {:ok, %{attachment: %{admission: :main}}} = MediaSupervisor.snapshot("sip-in")
    room = TelephonyHarnessBackend.claim(backend).call
    assert :ok = Vxpipe.CallEngine.hangup_call(plan.tenant_id, plan.room_id, room.incarnation_id)
    assert {:ok, {^ip, _, bytes}} = :gen_udp.recv(phone, 0, 3000)
    assert %{method: "BYE"} = bye = Message.parse!(bytes)
    :ok = :gen_udp.send(phone, ip, port, Message.encode(Message.response(bye, 200, "OK")))

    assert_receive {:test_usage_observations,
                    [
                      %{
                        outcome: :succeeded,
                        measurement: %{
                          component: "connection_duration",
                          provenance: :locally_measured
                        }
                      }
                    ]},
                   3000

    refute_received {:test_usage_observations, [%{outcome: :succeeded}]}

    case client do
      :carrier ->
        assert_receive {:sip_event, %{leg_id: "qa-out", kind: :answered}}, 5000
        assert_receive {:sip_event, %{leg_id: "qa-out", kind: :ended, end_reason: :hangup}}, 5000

      task ->
        assert {_, 0} = Task.await(task, 12000)
    end
  end

  @tag :integration
  test "a busy SIP destination leaves the original caller in the room" do
    alias Sipper.Message
    {client, phone, plan, backend, _, ip, port, invite} = begin_sip_transfer()
    {:ok, leg} = LegSupervisor.lookup_outgoing(@outgoing_leg_id)
    monitor = Process.monitor(leg)
    # Ensure the leg has received the monitor before the peer can end the attempt.
    _ = :sys.get_state(leg)

    response =
      Message.response(invite, 486, "Busy Here")
      |> Message.put("To", Message.get(invite, "To") <> ";tag=busy")

    :ok = :gen_udp.send(phone, ip, port, Message.encode(response))
    assert {:ok, {^ip, _, ack}} = :gen_udp.recv(phone, 0, 2000)
    assert %{method: "ACK"} = Message.parse!(ack)
    assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}, 3000
    assert_receive {:test_usage_observations, [%{outcome: :failed}]}, 1000
    refute_received {:test_usage_observations, [%{outcome: :succeeded}]}
    assert {:ok, %{attachment: %{admission: :main}}} = MediaSupervisor.snapshot("sip-in")
    room = TelephonyHarnessBackend.claim(backend).call
    assert :ok = Vxpipe.CallEngine.hangup_call(plan.tenant_id, plan.room_id, room.incarnation_id)
    assert {_, 0} = Task.await(client, 12000)
  end

  defp begin_sip_transfer(carrier \\ nil) do
    alias Sipper.Message
    {speech, client, phone, plan, backend} = start_sip_room(carrier)
    request_transfer(speech)
    assert_receive {:test_tts_transport_started, briefing, _}, 3000

    TestTextToSpeechTransport.deliver_control(
      briefing,
      ~s({"type":"Connected","request_id":"briefing-ready"})
    )

    assert {:ok, {ip, port, raw}} = :gen_udp.recv(phone, 0, 3000)

    assert %{method: "INVITE", request_uri: "sip:+15550001002@127.0.0.1"} =
             invite = Message.parse!(raw)

    {client, phone, plan, backend, briefing, ip, port, invite}
  end

  @tag :integration
  test "an automatic phone handler's first RTP frame reaches the caller after admission" do
    alias Sipper.Message
    alias Vxpipe.Gateway.Telephony.SIP.SDP
    {_, caller, phone, _, _} = start_sip_room(nil, :automatic)
    assert {:ok, {ip, port, raw}} = :gen_udp.recv(phone, 0, 3000)
    assert %{method: "INVITE"} = invite = Message.parse!(raw)
    {:ok, peer} = :inet.port(phone)
    {:ok, media} = :gen_udp.open(0, [:binary, ip: ip, active: false])
    {:ok, remote} = :inet.port(media)

    response =
      Message.response(invite, 200, "OK")
      |> Message.put("To", Message.get(invite, "To") <> ";tag=staff")
      |> Message.put("Contact", "<sip:staff@127.0.0.1:#{peer}>")
      |> Message.set_body(SDP.description(ip, remote, 101), "application/sdp")

    :ok = :gen_udp.send(phone, ip, port, Message.encode(response))
    assert {:ok, {^ip, local, _}} = :gen_udp.recv(media, 0, 2000)
    # Only the very first 20 ms carry this loud alternating waveform.
    for seq <- 1..5 do
      payload =
        if seq == 1,
          do: :binary.copy(<<144, 144, 144, 144, 16, 16, 16, 16>>, 20),
          else: :binary.copy(<<255>>, 160)

      packet =
        ExRTP.Packet.new(payload,
          payload_type: 0,
          ssrc: 456,
          timestamp: seq * 160,
          sequence_number: seq
        )

      :ok = :gen_udp.send(media, ip, local, ExRTP.Packet.encode(packet))
    end

    assert {:ok, %{attachment: %{admission: :main}}} = await_transfer_state(:main)
    assert_greeting(caller, System.monotonic_time(:millisecond) + 2000)
  end

  defp assert_greeting(caller, deadline) do
    remaining = max(0, deadline - System.monotonic_time(:millisecond))
    assert {:ok, {_, _, bytes}} = :gen_udp.recv(caller, 0, remaining)
    {:ok, packet} = ExRTP.Packet.decode(bytes)
    # Match the 1 kHz polarity pattern. Ringback and silence cannot satisfy it.
    matches = :binary.matches(packet.payload, <<144, 144, 144, 32, 16, 16, 16>>)

    if length(matches) < 18 do
      assert_greeting(caller, deadline)
    end
  end

  defp dial_automatic(peer, port) do
    alias Sipper.Message
    alias Vxpipe.Gateway.Telephony.SIP.SDP
    ip = {127, 0, 0, 1}
    {:ok, socket} = :gen_udp.open(peer, [:binary, ip: ip, active: false])
    {:ok, media} = :gen_udp.open(0, [:binary, ip: ip, active: false])
    {:ok, remote} = :inet.port(media)

    invite =
      Message.request("INVITE", "sip:+15550001000@127.0.0.1")
      |> Message.add("Via", "SIP/2.0/UDP 127.0.0.1:#{peer};branch=z9hG4bKphone;rport")
      |> Message.add("From", "<sip:+15550001001@127.0.0.1>;tag=caller")
      |> Message.add("To", "<sip:+15550001000@127.0.0.1>")
      |> Message.add("Call-ID", "automatic-#{peer}")
      |> Message.add("CSeq", "1 INVITE")
      |> Message.add("Max-Forwards", "70")
      |> Message.add("Contact", "<sip:caller@127.0.0.1:#{peer}>")
      |> Message.set_body(SDP.description(ip, remote, 101), "application/sdp")

    :ok = :gen_udp.send(socket, ip, port, Message.encode(invite))

    final =
      Enum.reduce([100, 180, 200], nil, fn code, _ ->
        assert {:ok, {^ip, ^port, raw}} = :gen_udp.recv(socket, 0, 3000)
        assert %{status: ^code} = Message.parse!(raw)
      end)

    ack =
      %{invite | request_uri: Sipper.Dialog.remote_target(final), method: "ACK"}
      |> Message.delete("Content-Type")
      |> Message.put("Via", "SIP/2.0/UDP 127.0.0.1:#{peer};branch=z9hG4bKack;rport")
      |> Message.put("To", Message.get(final, "To"))
      |> Message.put("CSeq", "1 ACK")

    :ok = :gen_udp.send(socket, ip, port, Message.encode(Message.set_body(ack, "")))
    media
  end

  defp start_sip_room(carrier \\ nil, mode \\ :screened) do
    alias Vxpipe.Gateway.Telephony.SIP.Trunk
    alias Vxpipe.Gateway.TestTelephonyServiceRepository

    incoming_number = if carrier, do: carrier.destination, else: "+15550001000"

    incoming_connection =
      if carrier, do: %{sip_credential_id: carrier.login_id}, else: %{connection_type: "sip"}

    scenario =
      TelnyxCallScenario.build(
        self(),
        :binary.copy(<<1>>, 32),
        :forbidden,
        "sip-in",
        @outgoing_leg_id,
        phone_only: mode == :automatic,
        caller_stt: :pcmu,
        incoming_number: incoming_number,
        incoming_connection: incoming_connection,
        staff_service: "staff-phone",
        staff_caller_id: %{type: "number", number: "+15550001000"},
        tools: %{"end_call" => %{type: "platform", tool: "hangup"}}
      )

    options =
      Keyword.merge(scenario.service_options, connection_type: "sip", public_base_url: nil)

    staff =
      Keyword.merge(options,
        id: "staff-phone",
        ingress_key: "staff-in",
        provider_connection_id: "local-staff"
      )

    options =
      if carrier do
        Keyword.merge(options,
          provider_connection_id: carrier.config[:trunk],
          outbound_number: carrier.origin,
          sip_credential_id: carrier.login_id,
          ingress_key: "qa-in"
        )
      else
        options
      end

    service = TestTelephonyServiceRepository.configured(options)

    plan =
      scenario.plan
      |> TestTelephonyServiceRepository.pin_plan(options)
      |> TestTelephonyServiceRepository.pin_plan(staff)

    claim = %{
      scenario.claim
      | call: %{scenario.claim.call | plan: plan},
        connection_type: "sip",
        provider_connection_id: options[:provider_connection_id],
        remote_attempt_id: nil,
        provider_call_leg_id: nil,
        provider_event_id: nil,
        provider_call_control_id: nil,
        provider_call_session_id: nil
    }

    registry = TestTelephonyServiceRepository.registry(enabled: true, services: [options, staff])

    {connector, outgoing} = scenario.runtime_options[:outbound_leg_connector]
    outgoing = Keyword.put(outgoing, :usage_reporter, {Vxpipe.Gateway.TestUsageReporter, self()})

    runtime =
      Keyword.merge(scenario.runtime_options,
        service_registry: registry,
        outbound_leg_connector: {connector, Keyword.put(outgoing, :service_registry, registry)}
      )

    backend =
      start_supervised!(
        {TelephonyHarnessBackend, claim: claim, runtime_options: runtime},
        id: :sip
      )

    ip = {127, 0, 0, 1}
    [peer] = Vxpipe.Gateway.TestSIPCaller.ports(1)

    {:ok, phone} = :gen_udp.open(0, [:binary, ip: ip, active: false])
    {:ok, destination} = :inet.port(phone)

    ingress = {CallIngress, backend: TelephonyHarnessBackend.backend(backend)}

    local = [
      ip: ip,
      port: 0,
      domain: "127.0.0.1",
      peers: [{ip, destination}],
      media_ip: ip,
      media_ports: 28200..28219,
      remote_media_ips: [ip],
      remote_media_ports: 1024..65535,
      numbers: [],
      ingress: ingress
    ]

    staff_trunk = Keyword.put(local, :service, TestTelephonyServiceRepository.configured(staff))
    start_supervised!({Trunk, staff_trunk}, id: :staff)
    on_exit(fn -> stop_room(plan.tenant_id, plan.room_id) end)

    client =
      if carrier do
        config =
          Keyword.merge(carrier.config,
            tenant: plan.tenant_id,
            name: "primary-phone",
            service: service,
            ingress: ingress
          )

        start_supervised!({Trunk, config}, id: :registered_caller, restart: :temporary)
        TestSIPCarrier.dial_room(carrier, service)
      else
        options =
          Keyword.merge(local,
            service: service,
            numbers: [incoming_number],
            peers: [{ip, peer}],
            media_ports: 28000..28019
          )

        trunk = start_supervised!({Trunk, options})

        if mode == :automatic,
          do: dial_automatic(peer, Trunk.port(trunk)),
          else: Vxpipe.Gateway.TestSIPCaller.dial(peer, Trunk.port(trunk))
      end

    if mode == :automatic do
      {nil, client, phone, plan, backend}
    else
      assert_receive {:test_stt_transport_started, speech, _}, 8000

      TestSpeechToTextTransport.deliver(
        speech,
        ~s({"type":"Connected","request_id":"sip","sequence_id":0})
      )

      assert_receive {:test_tts_transport_started, voice, _}, 6000

      TestTextToSpeechTransport.deliver_control(
        voice,
        ~s({"type":"Connected","request_id":"sip"})
      )

      assert :ok = Vxpipe.CallEngine.TestCallStartup.await_open(plan)
      assert {:ok, %{attachment: %{admission: :main}}} = MediaSupervisor.snapshot("sip-in")
      {speech, client, phone, plan, backend}
    end
  end

  test "direct inbound attempt attaches once, exchanges audio and ends without socket claims" do
    direct_inbound(:hangup)
  end

  test "direct owner crash releases incoming room, media and leg" do
    direct_inbound(:owner_lost)
  end

  defp direct_inbound(ending) do
    alias Vxpipe.Gateway.{MemoryPeer, TestTelephonyServiceRepository}
    alias Vxpipe.CallEngine.Telephony.{Event, MediaPacket}
    peer = start_supervised!({MemoryPeer, self()}, restart: :temporary)

    scenario =
      TelnyxCallScenario.build(
        peer,
        :binary.copy(<<1>>, 32),
        :forbidden,
        "memory-in",
        "memory-out"
      )

    options =
      Keyword.merge(scenario.service_options, connection_type: "memory", public_base_url: nil)

    service = TestTelephonyServiceRepository.configured(options)
    plan = TestTelephonyServiceRepository.pin_plan(scenario.plan, options)

    claim = %{
      scenario.claim
      | call: %{scenario.claim.call | plan: plan},
        connection_type: "memory",
        remote_attempt_id: "attempt",
        provider_call_leg_id: nil,
        provider_event_id: nil,
        provider_call_control_id: nil,
        provider_call_session_id: nil
    }

    backend =
      start_supervised!(
        {TelephonyHarnessBackend,
         claim: claim,
         runtime_options:
           Keyword.put(
             scenario.runtime_options,
             :service_registry,
             TestTelephonyServiceRepository.registry(enabled: true, services: [options])
           )},
        id: :memory
      )

    ingress = [backend: TelephonyHarnessBackend.backend(backend)]

    event = %Event{
      kind: :incoming,
      provider: :telnyx,
      provider_call_control_id: nil,
      provider_connection_id: claim.provider_connection_id,
      connection_type: "memory",
      remote_attempt_id: "attempt",
      from: "+15550001001",
      to: "+15550001000",
      occurred_at: DateTime.utc_now()
    }

    on_exit(fn ->
      stop_room(plan.tenant_id, plan.room_id)
      LegSupervisor.stop(service.identity, "attempt")
    end)

    assert :ok = CallIngress.handle_event(ingress, service, event, nil)
    assert_receive {:attached, binding}, 2_000
    assert :ok = CallIngress.handle_event(ingress, service, event, nil)

    edited =
      TestTelephonyServiceRepository.configured(Keyword.put(options, :media_token_ttl_ms, 90_000))

    assert {:error, :telephony_leg_mismatch} =
             CallIngress.handle_event(ingress, edited, event, nil)

    refute_received {:attached, _}
    start = %{event | kind: :media_started, stream_id: "direct"}

    assert {:error, :telephony_leg_mismatch} =
             MemoryPeer.dispatch(peer, %{start | remote_attempt_id: "other"})

    assert :ok = MemoryPeer.dispatch(peer, start)
    assert {:ok, %{attachment: %{admission: :main}}} = MediaSupervisor.snapshot("memory-in")
    assert_receive {:test_stt_transport_started, speech, _}, 3_000

    TestSpeechToTextTransport.deliver(
      speech,
      ~s({"type":"Connected","request_id":"direct","sequence_id":0})
    )

    assert_receive {:test_tts_transport_started, voice, _}, 3_000

    TestTextToSpeechTransport.deliver_control(
      voice,
      ~s({"type":"Connected","request_id":"direct"})
    )

    assert :ok = Vxpipe.CallEngine.TestCallStartup.await_open(plan)
    encoder = Membrane.Opus.Encoder.Native.create(16_000, 1, 2_048, -1_000, 3_001)

    assert {:ok, payload} =
             Membrane.Opus.Encoder.Native.encode_packet(
               encoder,
               :binary.copy(<<0::16>>, 320),
               320
             )

    packet = %MediaPacket{
      payload: payload,
      codec: :opus,
      sample_rate: 16_000,
      channels: 1,
      sequence_number: 1,
      timestamp: 0
    }

    assert :ok =
             MemoryPeer.dispatch(peer, %{start | kind: :media, media: packet, sequence_number: 1})

    assert_receive {:test_stt_audio, ^speech, ^payload}, 2_000
    assert_receive {:memory_audio, %{payload: audio}}, 2_000
    assert byte_size(audio) > 0
    monitor = Process.monitor(binding.leg)
    assert {:ok, %{connection: connection}} = MediaSupervisor.snapshot("memory-in")
    media_ref = Process.monitor(connection)

    assert {:ok, room_ref} =
             Vxpipe.CallEngine.monitor_room(
               binding.tenant_id,
               binding.room_id,
               binding.incarnation_id
             )

    case ending do
      :hangup ->
        assert :ok = MemoryPeer.dispatch(peer, %{event | kind: :ended, end_reason: :hangup})

      :owner_lost ->
        Process.exit(peer, :kill)
    end

    assert_receive {:DOWN, ^monitor, :process, _, :normal}, 3_000
    assert_receive {:DOWN, ^media_ref, :process, ^connection, _}, 3_000
    assert_receive {:DOWN, ^room_ref, :process, _, _}, 3_000
  end

  @tag initial_outcome: :ready
  test "room death during a blocked incoming answer retains the carrier owner until ended",
       context do
    TelephonyHarnessBackend.block_answer(context.backend, self())
    observer = self()

    start_supervised!(
      {Task,
       fn ->
         send(
           observer,
           {:incoming_response, post_fixture(context, "call-initiated-incoming").status}
         )
       end}
    )

    assert_receive {:incoming_answer_pending, worker}, 2_000
    on_exit(fn -> send(worker, :reject_incoming_answer) end)
    worker_monitor = Process.monitor(worker)
    assert {:ok, leg} = LegSupervisor.lookup(context.service_identity, "inbound-call-leg")
    leg_monitor = Process.monitor(leg)
    claim = TelephonyHarnessBackend.claim(context.backend)
    refute_received {:test_telephony_answer, _}
    refute_received {:test_agent_runtime_model_preparing, _}

    assert :ok =
             Vxpipe.CallEngine.end_call(
               claim.call.tenant_key,
               claim.call.room_id,
               claim.call.incarnation_id
             )

    assert_receive {:test_telephony_end_leg, request}, 2_000
    assert request.leg.provider_call_control_id == "inbound-call-control"
    assert_receive {:incoming_response, 200}
    refute_received {:DOWN, ^leg_monitor, :process, ^leg, _}

    assert post_fixture(context, "call-hangup-incoming", %{"call_leg_id" => "inbound-call-leg"}).status ==
             200

    # Carrier termination does not drain a still-pending local command.
    assert {:ok, ^leg} = LegSupervisor.lookup(context.service_identity, "inbound-call-leg")
    send(worker, :reject_incoming_answer)
    assert_receive {:DOWN, ^worker_monitor, :process, ^worker, :normal}, 2_000
    assert_receive {:DOWN, ^leg_monitor, :process, ^leg, :normal}
    refute_received {:test_telephony_answer, _}
  end

  for stage <- [:before_media, :after_media] do
    @tag initial_outcome: :ready
    @tag carrier_hangup: stage
    test "signed incoming hangup ends its exact room #{stage}", context do
      assert post_fixture(context, "call-initiated-incoming").status == 200
      assert_receive {:test_telephony_answer, answer}, 2_000
      claim = TelephonyHarnessBackend.claim(context.backend)

      assert {:ok, monitor} =
               Vxpipe.CallEngine.monitor_room(
                 context.plan.tenant_id,
                 context.plan.room_id,
                 claim.call.incarnation_id
               )

      if context.carrier_hangup == :after_media do
        assert post_fixture(context, "call-answered-incoming").status == 200

        transport =
          start_supervised!(
            Supervisor.child_spec({TestTelephonySocket, observer: self()}, restart: :temporary)
          )

        assert {:ok, _binding, _socket} =
                 TestTelephonySocket.open(transport, TelephonyMediaSocket, fn ->
                   TelnyxFixture.open_media(context.endpoint, answer.media_url, %{
                     "call_control_id" => "inbound-call-control",
                     "call_session_id" => "inbound-call-session",
                     "client_state" => ClientState.encode(@incoming_leg_id),
                     "from" => "+15550001001",
                     "stream_id" => "inbound-stream",
                     "to" => "+15550001000"
                   })
                 end)
      end

      assert post_fixture(context, "call-hangup-incoming", %{
               "call_leg_id" => "unrelated-leg"
             }).status != 200

      refute_received {:DOWN, ^monitor, :process, _, _}

      assert post_fixture(context, "call-hangup-incoming", %{
               "call_leg_id" => "inbound-call-leg"
             }).status == 200

      assert_receive {:DOWN, ^monitor, :process, _, {:shutdown, :remote_hangup}}, 2_000
    end
  end

  for {field, recognition, settings} <- [
        {"conversation_languages", %{}, %{conversation_languages: ["fr-FR"]}},
        {"languages", %{languages: ["fr"]}, %{}},
        {"language_code", %{options: %{language_code: "fr"}}, %{}}
      ] do
    @tag initial_outcome: :ready,
         caller_recovery: true,
         recognition_options: recognition,
         call_settings: settings
    test "a caller configured for French via #{field} does not receive the English callback recording",
         context do
      {speech, _} = start_recovery_call(context)

      [{media, _}] =
        Registry.lookup(
          Vxpipe.Gateway.Media.Registry,
          {:telephony_media_session, @incoming_leg_id}
        )

      monitor = Process.monitor(media)
      GenServer.stop(speech, :normal)
      assert_receive {:DOWN, ^monitor, :process, ^media, _reason}, 2_000
      refute_receive {:test_recovery_playback, _, _}
    end
  end

  @tag initial_outcome: :ready, caller_recovery: true
  @tag recovery_permission: true
  test "a delayed playout request without its cleared output grant is inert", context do
    {_speech, _socket} = start_recovery_call(context)

    [{room, _}] =
      Registry.lookup(
        Vxpipe.CallEngine.RoomRegistry,
        {context.plan.tenant_id, context.plan.room_id}
      )

    [{media, _}] =
      Registry.lookup(Vxpipe.Gateway.Media.Registry, {:telephony_media_session, @incoming_leg_id})

    send(media, {:play_caller_recovery, room, "retired-grant", :hearing, 0})
    assert :sys.get_state(media).recovery_cue == nil
  end

  @tag initial_outcome: :ready, caller_recovery: true, caller_vad: true, commercial: true
  test "a completed short acknowledgment leaves its recognizer listening after the offset deadline",
       context do
    {speech, _socket} = start_recovery_call(context)

    [{room, _}] =
      Registry.lookup(
        Vxpipe.CallEngine.RoomRegistry,
        {context.plan.tenant_id, context.plan.room_id}
      )

    wire = Vxpipe.CallEngine.TestElevenLabsScribeTransport
    wire.deliver(speech, {:partial, "Okay"})
    {capability, turn} = await_open_question(room, System.monotonic_time(:millisecond) + 2_000)
    state = :sys.get_state(capability)

    send(
      capability,
      {:vxpipe_acoustic_activity, state.session, turn, :speech_ended,
       %{
         source_epoch: state.acoustic_epoch,
         sequence: 1,
         at_ms: System.monotonic_time(:millisecond)
       }}
    )

    %{stall_watch: %{token: token}} = :sys.get_state(capability)

    wire.deliver(speech, {:segment, "Okay."})
    wire.deliver(speech, {:partial, ""})
    assert_receive {:test_agent_runtime_stream, _, _}, 3_000
    send(capability, {:stt_stall_timeout, token})
    settled = :sys.get_state(capability)
    assert settled.session == state.session
    assert settled.stall_watch == nil
    assert settled.reported_stall == nil
    assert :sys.get_state(room).connections[@incoming_leg_id].speech_recovery == :eligible
    refute_received {:scribe_started, _}
    refute_received {:test_recovery_playback, _, _}
  end

  @tag initial_outcome: :ready, caller_recovery: true, caller_vad: true, commercial: true
  test "a 16 kHz room sends recovery audio over the existing Telnyx socket", context do
    config = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    Application.put_env(
      :vxpipe_call_engine,
      Vxpipe.CallEngine.Application,
      Keyword.update!(
        config,
        :room_mixer,
        &Keyword.merge(&1, sample_rate: 16_000, frame_samples: 320)
      )
    )

    {room, replacement, socket} = start_stalled_recovery(context)
    mixer = :sys.get_state(room).room_mixer

    assert {:ok, %{sample_rate: 16_000, frame_samples: 320}} =
             Vxpipe.CallEngine.RoomMixer.ingress_configuration(mixer)

    Vxpipe.CallEngine.TestElevenLabsScribeTransport.deliver(replacement, {:ready, "fresh-scribe"})
    await_recovery_phase(room, :awaiting_repeat, System.monotonic_time(:millisecond) + 9_000)
    assert_receive {:test_phone_output, ^socket, first}, 2000

    media =
      if JSON.decode!(first)["event"] == "clear" do
        assert_receive {:test_phone_output, ^socket, next}, 2000
        JSON.decode!(next)
      else
        JSON.decode!(first)
      end

    assert %{"event" => "media", "media" => %{"payload" => payload}} = media

    pcm =
      Membrane.Opus.Decoder.Native.decode_packet(
        Membrane.Opus.Decoder.Native.create(16_000, 1),
        Base.decode64!(payload)
      )

    assert byte_size(pcm) == 640
  end

  @tag initial_outcome: :ready, caller_recovery: true, caller_vad: true, commercial: true
  test "a stalled open question replaces recognition on the same caller media socket", context do
    {room, replacement, socket} = start_stalled_recovery(context)
    capability = :sys.get_state(room).connections[@incoming_leg_id].speech_to_text.capability
    state = :sys.get_state(capability)

    frame =
      struct(
        Vxpipe.CallEngine.Media.AudioFrame,
        Map.merge(
          state.identity,
          Map.merge(state.media_format, %{
            track_id: "phone",
            sequence_number: 1279,
            timestamp: 0,
            received_at: System.monotonic_time(:millisecond),
            payload: <<0::320>>
          })
        )
      )

    # Phone packets can arrive before a replacement channel can service calls.
    channel = Vxpipe.CallEngine.Speech.Channel.address(state.session)
    :ok = :sys.suspend(channel)

    try do
      parent = self()

      start_supervised!(
        {Task,
         fn ->
           send(
             parent,
             {:early_audio,
              Vxpipe.CallEngine.Capability.SpeechToText.push_audio(capability, frame)}
           )
         end}
      )

      assert_receive {:early_audio, {:error, :policy_denied}}, 500
    after
      :sys.resume(channel)
    end

    refute_received {:scribe_audio, ^replacement, _}
    Vxpipe.CallEngine.TestElevenLabsScribeTransport.deliver(replacement, {:ready, "fresh-scribe"})
    await_recovery_phase(room, :awaiting_repeat, System.monotonic_time(:millisecond) + 9_000)
    assert_receive {:test_phone_output, ^socket, packet}, 2_000
    assert JSON.decode!(packet)["event"] in ["clear", "media"]

    Vxpipe.CallEngine.TestElevenLabsScribeTransport.deliver(
      replacement,
      {:segment, "Do you service commercial properties?"}
    )

    Vxpipe.CallEngine.TestElevenLabsScribeTransport.deliver(replacement, {:partial, ""})
    assert_receive {:test_agent_runtime_stream, _provider, _request}, 3_000
    refute_received {:test_agent_runtime_stream, _, _}
    refute_received {:test_recovery_playback, _, _}
  end

  @tag initial_outcome: :ready, caller_recovery: true, caller_vad: true, commercial: true
  test "speaking during the repeat prompt sends only the fresh question to the agent",
       context do
    {room, replacement, socket} = start_stalled_recovery(context)
    wire = Vxpipe.CallEngine.TestElevenLabsScribeTransport
    wire.deliver(replacement, {:ready, "fresh-scribe"})
    await_recovery_phase(room, :repeat, System.monotonic_time(:millisecond) + 9_000)

    # A phone packet must reach the new provider before we inject recognition results.
    send_caller_audio(socket)
    assert_receive {:scribe_audio, ^replacement, pcm}, 2_000
    assert byte_size(pcm) > 0

    question = "Do you serve office buildings?"
    wire.deliver(replacement, {:partial, question})
    await_recovery_phase(room, :speaking, System.monotonic_time(:millisecond) + 2_000)
    wire.deliver(replacement, {:segment, question})
    wire.deliver(replacement, {:partial, ""})

    assert_receive {:test_agent_runtime_stream, provider, request}, 3_000
    messages = Enum.map(request.messages, & &1.content)
    assert Enum.count(messages, &String.contains?(&1, question)) == 1
    refute Enum.any?(messages, &String.contains?(&1, "Do you service commercial properties?"))
    refute Enum.any?(messages, &String.contains?(&1, ["trouble hearing", "repeat it"]))

    {:ok, response} =
      ModelResponse.new(text: TestDialogue.speaker("Yes, we serve office buildings."))

    send(provider, {:test_agent_runtime_response, {:ok, response}})
    assert_receive {:test_tts_control, _, speak}, 2_000
    assert %{"type" => "Speak", "text" => "Yes, we serve office buildings."} = JSON.decode!(speak)
    refute_received {:test_agent_runtime_stream, _, _}
    refute_received {:test_recovery_playback, _, _}
  end

  @tag initial_outcome: :ready, caller_recovery: true
  test "a confirmed recognizer disconnect gets one fresh allocation while phone audio remains healthy",
       context do
    {speech, _socket} = start_recovery_call(context)
    GenServer.stop(speech, :normal)
    assert_receive {:scribe_started, replacement}, 2_000
    refute_received {:test_recovery_playback, _, _}
    GenServer.stop(replacement, :normal)
    assert_receive {:test_recovery_playback, "inbound-call-control", _id}, 2_000
    refute_received {:scribe_started, _}
  end

  @tag initial_outcome: :ready, caller_recovery: true, caller_vad: true, commercial: true
  test "a caller hangup during replacement admission retires recognition and carrier ownership",
       context do
    {room, replacement, _socket} = start_stalled_recovery(context)
    assert {:ok, leg} = LegSupervisor.lookup(context.service_identity, "inbound-call-leg")
    leg_monitor = Process.monitor(leg)
    room_monitor = Process.monitor(room)
    wire_monitor = Process.monitor(replacement)

    assert post_fixture(context, "call-hangup-incoming", %{"call_leg_id" => "inbound-call-leg"}).status ==
             200

    assert_receive {:DOWN, ^room_monitor, :process, ^room, {:shutdown, :remote_hangup}}, 2_000
    assert_receive {:DOWN, ^wire_monitor, :process, ^replacement, _reason}, 2_000
    assert_receive {:DOWN, ^leg_monitor, :process, ^leg, :normal}, 2_000
    refute_received {:scribe_started, _}
    refute_received {:test_recovery_playback, _, _}
    refute_received {:test_telephony_end_leg, _}
  end

  @tag initial_outcome: :ready,
       caller_recovery: true,
       caller_vad: true,
       commercial: true,
       background_tool: true
  test "a non-blocking tool continues through a recognition failure and repeated question",
       context do
    previous = Application.fetch_env(:vxpipe_call_engine, :blocking_tool_observer)
    Application.put_env(:vxpipe_call_engine, :blocking_tool_observer, self())

    on_exit(fn ->
      case previous do
        {:ok, observer} ->
          Application.put_env(:vxpipe_call_engine, :blocking_tool_observer, observer)

        :error ->
          Application.delete_env(:vxpipe_call_engine, :blocking_tool_observer)
      end
    end)

    {speech, socket} = start_recovery_call(context)
    wire = Vxpipe.CallEngine.TestElevenLabsScribeTransport
    wire.deliver(speech, {:segment, "Start the lookup."})
    wire.deliver(speech, {:partial, ""})
    assert_receive {:test_agent_runtime_stream, provider, _}, 3_000

    assert {:ok, tool} =
             ToolCall.new(id: "background-lookup", name: "wait_for_test", arguments: %{})

    assert {:ok, response} =
             ModelResponse.new(text: TestDialogue.speaker("Checking."), tool_calls: [tool])

    send(provider, {:test_agent_runtime_response, {:ok, response}})
    assert_receive {:test_blocking_tool_started, worker}, 2_000

    {room, replacement, ^socket} = start_stalled_recovery(context, {speech, socket})
    wire.deliver(replacement, {:ready, "new-recognizer"})
    await_recovery_phase(room, :repeat, System.monotonic_time(:millisecond) + 9_000)
    wire.deliver(replacement, {:segment, "Do you serve offices?"})
    wire.deliver(replacement, {:partial, ""})
    assert_receive {:test_agent_runtime_stream, answer, request}, 3_000

    assert [
             %{
               invocation_id: "background-lookup",
               conversation_mode: :non_blocking,
               status: :running
             }
           ] = request.pending_invocations

    assert {:ok, reply} = ModelResponse.new(text: TestDialogue.speaker("Yes."))
    send(answer, {:test_agent_runtime_response, {:ok, reply}})
    observer = self()
    media = :sys.get_state(room).connections[@incoming_leg_id].pid

    :ok =
      :sys.install(
        media,
        {make_ref(),
         fn
           state,
           {:in, {:vxpipe_event, %Vxpipe.CallEngine.Event.ToolCallCompleted{} = event}},
           _ ->
             send(observer, {:tool_completed, event.tool_call_id, event.result})
             state

           state, _, _ ->
             state
         end, nil}
      )

    send(worker, :release_test_tool)
    assert_receive {:tool_completed, "background-lookup", %{"released" => true}}, 3_000
    refute_received {:test_blocking_tool_started, _}
  end

  for failure <- [:readiness_timeout, :playout_failure, :no_repeat, :replacement_failure] do
    @tag initial_outcome: :ready, caller_recovery: true, caller_vad: true, commercial: true
    @tag recovery_scenario: true
    test "recovery enters carrier fallback once on #{failure}", context do
      {room, replacement, _socket} = start_stalled_recovery(context)

      case unquote(failure) do
        :readiness_timeout ->
          expire_recovery(room, :hearing)

        :playout_failure ->
          await_recovery_phase(room, :hearing, System.monotonic_time(:millisecond) + 2_000)
          connection = :sys.get_state(room).connections[@incoming_leg_id]

          failed =
            {:caller_recovery_playout, connection.pid, @incoming_leg_id,
             connection.speech_recovery.token, :failed}

          send(room, failed)
          send(room, failed)

        :no_repeat ->
          Vxpipe.CallEngine.TestElevenLabsScribeTransport.deliver(
            replacement,
            {:ready, "replacement"}
          )

          expire_recovery(room, :awaiting_repeat)

        :replacement_failure ->
          Vxpipe.CallEngine.TestElevenLabsScribeTransport.deliver(
            replacement,
            {:ready, "replacement"}
          )

          GenServer.stop(replacement, :normal)
      end

      assert_receive {:test_recovery_playback, "inbound-call-control", id}, 2_000
      refute_received {:scribe_started, _}

      assert post_fixture(context, "call-playback-ended", %{
               "status" => "completed",
               "client_state" => Base.encode64(id)
             }).status == 200

      assert_receive {:test_telephony_end_leg, _}, 2_000

      assert post_fixture(context, "call-hangup-incoming", %{"call_leg_id" => "inbound-call-leg"}).status ==
               200

      refute_received {:test_recovery_playback, _, _}
    end
  end

  defp expire_recovery(room, phase) do
    await_recovery_phase(room, phase, System.monotonic_time(:millisecond) + 9_000)
    %{timer: {_, token}} = :sys.get_state(room).connections[@incoming_leg_id].speech_recovery
    send(room, {:caller_recovery_expired, @incoming_leg_id, token})
  end

  defp start_stalled_recovery(context),
    do: start_stalled_recovery(context, start_recovery_call(context))

  defp start_stalled_recovery(context, {speech, socket}) do
    [{room, _}] =
      Registry.lookup(
        Vxpipe.CallEngine.RoomRegistry,
        {context.plan.tenant_id, context.plan.room_id}
      )

    Vxpipe.CallEngine.TestElevenLabsScribeTransport.deliver(
      speech,
      {:partial, "Do you service commercial properties?"}
    )

    {capability, turn} = await_open_question(room, System.monotonic_time(:millisecond) + 2_000)
    session = :sys.get_state(capability).session

    send(
      capability,
      {:vxpipe_acoustic_activity, session, turn, :speech_ended,
       %{
         source_epoch: :sys.get_state(capability).acoustic_epoch,
         sequence: System.unique_integer([:positive, :monotonic]),
         at_ms: System.monotonic_time(:millisecond) - 4_000
       }}
    )

    assert_receive {:scribe_started, replacement}, 2_000
    refute replacement == speech
    {room, replacement, socket}
  end

  defp await_recovery_phase(room, phase, deadline) do
    connection = Map.fetch!(:sys.get_state(room).connections, @incoming_leg_id)

    case connection.speech_recovery do
      %{phase: ^phase} ->
        :ok

      other ->
        assert System.monotonic_time(:millisecond) < deadline,
               "recovery phase: #{inspect(if is_map(other), do: Map.take(other, [:phase, :ready?, :hearing_done?]), else: other)}"

        receive do
        after
          10 -> await_recovery_phase(room, phase, deadline)
        end
    end
  end

  defp await_open_question(room, deadline) do
    connection = Map.fetch!(:sys.get_state(room).connections, @incoming_leg_id)

    case connection.speech_to_text do
      %{turn: %{turn_ref: turn}, capability: capability} when is_reference(turn) ->
        {capability, turn}

      _ ->
        assert System.monotonic_time(:millisecond) < deadline, "caller turn never opened"

        receive do
        after
          10 -> await_open_question(room, deadline)
        end
    end
  end

  @tag initial_outcome: :ready, caller_recovery: true, commercial: true
  test "commercial-property barge-in interrupts phone output before the recognizer disconnects",
       context do
    {speech, socket, voice} = start_recovery_media(context)
    scribe = Vxpipe.CallEngine.TestElevenLabsScribeTransport
    scribe.deliver(speech, {:segment, "Do you offer gardening services?"})
    scribe.deliver(speech, {:partial, ""})
    assert_receive {:test_agent_runtime_stream, provider, _}, 3_000

    {:ok, response} =
      ModelResponse.new(text: TestDialogue.speaker("We offer gardening services."))

    send(provider, {:test_agent_runtime_response, {:ok, response}})
    assert_receive {:test_tts_control, ^voice, speak}, 2_000
    assert %{"type" => "Speak", "text" => "We offer gardening services."} = JSON.decode!(speak)
    assert_receive {:test_tts_control, ^voice, flush}, 2_000
    assert JSON.decode!(flush)["type"] == "Flush"

    TestTextToSpeechTransport.deliver_control(
      voice,
      ~s({"type":"SpeechStarted","request_id":"req","speech_id":"gardening"})
    )

    audio =
      TestTextToSpeechTransport.deliver_audio_with_result(
        voice,
        :binary.copy(<<1000::little-signed-16>>, 9_600)
      )

    assert_receive {:test_tts_audio_result, ^audio, :ok}, 2_000

    assert_receive {:test_phone_output, ^socket, ~s({"event":"media",) <> _}, 2_000
    scribe.deliver(speech, {:partial, "Do you service commercial properties?"})
    assert_receive {:test_phone_output, ^socket, ~s({"event":"clear"})}, 2_000
    assert_receive {:test_tts_control, ^voice, interrupt}, 2_000
    assert %{"type" => "Interrupt"} = JSON.decode!(interrupt)

    exhaust_recognition(speech)
    assert_receive {:test_recovery_playback, "inbound-call-control", id}, 2_000

    assert post_fixture(context, "call-playback-ended", %{
             "status" => "completed",
             "client_state" => Base.encode64(id)
           }).status == 200

    assert_receive {:test_telephony_end_leg, _}, 2_000
  end

  for {choice, expected} <- [
        {%{type: "incoming_number"}, "+15550001000"},
        {%{type: "number", number: "+15550001201"}, "+15550001201"}
      ] do
    @tag initial_outcome: :ready,
         caller_recovery: true,
         recovery_transfer: true,
         outbound_number: nil,
         staff_caller_id: choice
    test "a #{choice.type} caller ID submits one linked dial without a service default",
         context do
      {speech, _} = start_recovery_call(context)
      exhaust_recognition(speech)
      assert_receive {:test_transfer_announcement, "inbound-call-control", id}, 2_000
      refute_received {:test_linked_dial, _}

      for _duplicate <- 1..2 do
        assert post_fixture(context, "call-playback-ended", %{
                 "status" => "completed",
                 "client_state" => Base.encode64(id)
               }).status == 200
      end

      assert_receive {:test_wait_music, "inbound-call-control", _}, 2_000
      assert_receive {:test_linked_dial, request}, 2_000
      assert request.from == unquote(expected)
      assert request.to == "+15550001002"
      assert request.caller == "inbound-call-control"

      assert {:caller_recovery, :transfer_requested, request.id} in TelephonyHarnessBackend.operations(
               context.backend
             )

      refute_received {:test_linked_dial, _}
      refute_received {:test_telephony_end_leg, _}
    end
  end

  @tag initial_outcome: :ready,
       caller_recovery: true,
       recovery_transfer: true,
       managed_transfer: true
  test "both carrier owners join cleanup before transfer and settle their own terminal usage",
       context do
    {speech, _socket} = start_recovery_call(context)
    exhaust_recognition(speech)
    assert_receive {:test_transfer_announcement, _, announcement}, 2_000
    call = TelephonyHarnessBackend.claim(context.backend).call
    binding = Vxpipe.Gateway.CallAdmission.Cleanup.binding_for(call)
    assert {:ok, tracker} = Vxpipe.Gateway.CallCleanupSupervisor.lookup(binding)
    assert {:ok, caller} = LegSupervisor.lookup(context.service_identity, "inbound-call-leg")
    assert {:ok, peer} = LegSupervisor.lookup_outgoing("peer-" <> @incoming_leg_id)
    resources = Vxpipe.Gateway.CallCleanup.snapshot(tracker).resources
    assert %{kind: :incoming_leg, acknowledgement: :pending} = Map.fetch!(resources, caller)
    assert %{kind: :outgoing_leg, acknowledgement: :pending} = Map.fetch!(resources, peer)
    caller_ref = Process.monitor(caller)
    peer_ref = Process.monitor(peer)

    assert post_fixture(context, "call-playback-ended", %{
             "status" => "completed",
             "client_state" => Base.encode64(announcement)
           }).status == 200

    assert_receive {:test_linked_dial, request}, 2_000
    assert peer_event(context, request.id, "call.bridged").status == 200
    assert_receive {:test_stop_wait, "inbound-call-control", _}, 2_000
    stop_transfer_room!(context.plan)
    assert :sys.get_state(caller).recovery.phase == :bridged
    refute_received {:test_telephony_end_leg, _}

    assert peer_event(context, request.id, "call.hangup").status == 200

    assert_receive {:stored_carrier_usage,
                    %{
                      attempt_id: peer_attempt,
                      outcome: :succeeded,
                      provider: %{operation_id: "peer-leg"}
                    }},
                   2_000

    assert peer_attempt == request.id
    assert_receive {:DOWN, ^peer_ref, :process, ^peer, :normal}, 2_000

    assert Map.fetch!(Vxpipe.Gateway.CallCleanup.snapshot(tracker).resources, caller).acknowledgement ==
             :pending

    assert post_fixture(context, "call-hangup-incoming", %{"call_leg_id" => "inbound-call-leg"}).status ==
             200

    assert_receive {:stored_carrier_usage,
                    %{
                      attempt_id: @incoming_leg_id,
                      outcome: :succeeded,
                      provider: %{operation_id: "inbound-call-leg"}
                    }},
                   2_000

    assert_receive {:DOWN, ^caller_ref, :process, ^caller, :normal}, 2_000
    assert_receive {:incoming_cleanup_completed, ^binding, _}, 2_000
  end

  for outcome <- [:bridged, :no_answer, :busy, :rejected, :abandoned, :platform_after_bridge] do
    @tag initial_outcome: :ready, caller_recovery: true, recovery_transfer: true
    test "human fallback handles #{outcome} across AI room shutdown", context do
      {speech, _} = start_recovery_call(context)
      exhaust_recognition(speech)
      assert_receive {:test_transfer_announcement, _, id}, 2_000

      if unquote(outcome) in [:bridged, :abandoned],
        do: stop_transfer_room!(context.plan)

      assert post_fixture(context, "call-playback-ended", %{
               "status" => "completed",
               "client_state" => Base.encode64(id)
             }).status == 200

      assert_receive {:test_linked_dial, request}, 2_000
      assert {:ok, leg} = LegSupervisor.lookup(context.service_identity, "inbound-call-leg")

      case unquote(outcome) do
        :bridged ->
          assert peer_event(context, request.id, "call.bridged").status == 200
          assert :sys.get_state(leg).recovery.phase == :bridged
          refute_received {:test_telephony_end_leg, _}
          assert peer_event(context, request.id, "call.hangup").status == 200

          assert_receive {:test_telephony_end_leg,
                          %{leg: %{provider_call_control_id: "inbound-call-control"}}},
                         2_000

        :platform_after_bridge ->
          assert peer_event(context, request.id, "call.bridged").status == 200
          assert :sys.get_state(leg).recovery.phase == :bridged
          stop_transfer_room!(context.plan)
          assert :sys.get_state(leg).recovery.phase == :bridged
          refute_received {:test_telephony_end_leg, _}
          call = TelephonyHarnessBackend.claim(context.backend).call

          row = %{
            tenant_key: call.tenant_key,
            call_id: call.id,
            room_id: call.room_id,
            incarnation_id: call.incarnation_id,
            incarnation_binding_verified: true,
            hangup_requested_at: DateTime.utc_now(),
            gateway_cleanup_required: false
          }

          assert :requested = Vxpipe.Gateway.CallCleanupRecovery.reconcile(row, [])

          assert_receive {:test_telephony_end_leg,
                          %{leg: %{provider_call_control_id: "inbound-call-control"}}},
                         2_000

          assert_receive {:test_telephony_end_leg,
                          %{leg: %{provider_call_control_id: "peer-control"}}},
                         2_000

          refute {:caller_recovery, :transfer_abandoned, request.id} in TelephonyHarnessBackend.operations(
                   context.backend
                 )

          assert peer_event(context, request.id, "call.hangup").status == 200

        outcome when outcome in [:no_answer, :busy, :rejected] ->
          {cause, expected} =
            Keyword.fetch!(
              [
                no_answer: {"no_answer", :transfer_unanswered},
                busy: {"user_busy", :transfer_busy},
                rejected: {"call_rejected", :transfer_rejected}
              ],
              outcome
            )

          stop_transfer_room!(context.plan)
          refute_received {:test_telephony_end_leg, _}
          assert peer_event(context, request.id, "call.hangup", cause).status == 200
          assert_receive {:test_recovery_playback, "inbound-call-control", callback}, 2_000

          assert Enum.any?(
                   TelephonyHarnessBackend.operations(context.backend),
                   &match?({:caller_recovery, ^expected, _}, &1)
                 )

          refute_received {:test_telephony_end_leg, _}

          assert post_fixture(context, "call-playback-ended", %{
                   "status" => "completed",
                   "client_state" => Base.encode64(callback)
                 }).status == 200

          assert_receive {:test_telephony_end_leg,
                          %{leg: %{provider_call_control_id: "inbound-call-control"}}},
                         2_000

        :abandoned ->
          assert post_fixture(context, "call-hangup-incoming", %{
                   "call_leg_id" => "inbound-call-leg"
                 }).status == 200

          assert_receive {:test_telephony_end_leg,
                          %{leg: %{provider_call_control_id: "peer-control"}}},
                         2_000

          assert {:caller_recovery, :transfer_abandoned, request.id} in TelephonyHarnessBackend.operations(
                   context.backend
                 )

          assert peer_event(context, request.id, "call.hangup").status == 200
          refute_received {:test_recovery_playback, _, _}
      end
    end
  end

  @tag initial_outcome: :ready, caller_recovery: true, recovery_transfer: true
  test "a bridge arriving after the reconciliation deadline cannot reverse termination",
       context do
    {speech, _} = start_recovery_call(context)
    exhaust_recognition(speech)
    assert_receive {:test_transfer_announcement, _, id}, 2_000

    assert post_fixture(context, "call-playback-ended", %{
             "status" => "completed",
             "client_state" => Base.encode64(id)
           }).status == 200

    assert_receive {:test_linked_dial, request}, 2_000
    assert {:ok, leg} = LegSupervisor.lookup(context.service_identity, "inbound-call-leg")
    %{phase: :ringing, token: ring_timer} = :sys.get_state(leg).recovery
    send(leg, {:caller_recovery_expired, ring_timer})
    %{phase: :reconciling, token: reconciliation_timer} = :sys.get_state(leg).recovery
    refute_received {:test_telephony_end_leg, _}
    send(leg, {:caller_recovery_expired, reconciliation_timer})

    assert_receive {:test_telephony_end_leg, %{leg: %{provider_call_control_id: "peer-control"}}},
                   2_000

    assert_receive {:test_telephony_end_leg,
                    %{leg: %{provider_call_control_id: "inbound-call-control"}}},
                   2_000

    assert peer_event(context, request.id, "call.bridged").status == 200
    assert peer_event(context, request.id, "call.hangup").status == 200
    refute_received {:test_linked_dial, _}
    refute_received {:test_recovery_playback, _, _}

    assert {:caller_recovery, :transfer_unknown, request.id} in TelephonyHarnessBackend.operations(
             context.backend
           )
  end

  @tag initial_outcome: :ready, caller_recovery: true, recovery_transfer: true
  test "storage loss between announcement and dial selects callback without submitting a transfer",
       context do
    {speech, _} = start_recovery_call(context)
    exhaust_recognition(speech)
    assert_receive {:test_transfer_announcement, _, id}, 2_000
    TelephonyHarnessBackend.make_storage_unavailable(context.backend)

    assert post_fixture(context, "call-playback-ended", %{
             "status" => "completed",
             "client_state" => Base.encode64(id)
           }).status == 200

    assert_receive {:test_recovery_playback, "inbound-call-control", callback}, 2_000
    refute_received {:test_linked_dial, _}
    refute callback == id

    assert post_fixture(context, "call-playback-ended", %{
             "status" => "completed",
             "client_state" => Base.encode64(callback)
           }).status == 200

    assert_receive {:test_telephony_end_leg,
                    %{leg: %{provider_call_control_id: "inbound-call-control"}}},
                   2_000
  end

  defp peer_event(context, id, type, cause \\ "normal_clearing"),
    do:
      post_fixture(context, "recovery-peer-event", %{
        "client_state" => ClientState.encode(id),
        "event_type" => type,
        "cause" => cause
      })

  @tag initial_outcome: :ready, caller_recovery: true, recovery_transfer: true
  test "losing the agent voice on an established call announces the configured carrier transfer",
       context do
    {_speech, _socket, voice} = start_recovery_media(context)
    TestTextToSpeechTransport.disconnect(voice, :session_failed)

    assert_receive {:test_transfer_announcement, "inbound-call-control", id}, 2_000

    assert {:caller_recovery_reason, :agent_unavailable, id} in TelephonyHarnessBackend.operations(
             context.backend
           )

    refute_received {:test_linked_dial, _}

    assert post_fixture(context, "call-playback-ended", %{
             "status" => "completed",
             "client_state" => Base.encode64(id)
           }).status == 200

    assert_receive {:test_linked_dial, request}, 2_000
    assert request.caller == "inbound-call-control"
    refute_received {:test_transfer_announcement, _, _}
  end

  for fault <- [:recognizer_disconnected, :media_crash, :storage_outage] do
    @tag initial_outcome: :ready, caller_recovery: fault
    test "caller hears the carrier exit after #{fault}", context do
      {speech, _transport} = start_recovery_call(context)

      case unquote(fault) do
        :media_crash ->
          [{media, _}] =
            Registry.lookup(
              Vxpipe.Gateway.Media.Registry,
              {:telephony_media_session, @incoming_leg_id}
            )

          Process.exit(media, :kill)

        :storage_outage ->
          TelephonyHarnessBackend.make_storage_unavailable(context.backend)
          exhaust_recognition(speech)

        :recognizer_disconnected ->
          exhaust_recognition(speech)
      end

      assert_receive {:test_recovery_playback, "inbound-call-control", command_id}, 2_000

      assert {:caller_recovery, :announcement_requested, command_id} in TelephonyHarnessBackend.operations(
               context.backend
             )

      reason =
        if unquote(fault) == :media_crash,
          do: :media_process_lost,
          else: :speech_to_text_unavailable

      assert {:caller_recovery_reason, reason, command_id} in TelephonyHarnessBackend.operations(
               context.backend
             )

      refute_received {:test_telephony_end_leg, _}

      assert post_fixture(context, "call-playback-ended", %{
               "status" => "completed",
               "client_state" => Base.encode64("recovery-unrelated")
             }).status == 200

      refute_received {:test_telephony_end_leg, _}

      assert post_fixture(context, "call-playback-ended", %{
               "status" => "completed",
               "client_state" => Base.encode64(command_id)
             }).status == 200

      assert_receive {:test_telephony_end_leg, request}, 2_000
      assert request.reason == reason
      assert request.leg.leg_id == @incoming_leg_id

      assert post_fixture(context, "call-playback-ended", %{
               "status" => "completed",
               "client_state" => Base.encode64(command_id)
             }).status == 200

      refute_received {:test_telephony_end_leg, _}
    end
  end

  @tag initial_outcome: :ready, caller_recovery: true, command_mode: "blocked-playback"
  test "losing the playback observer waits for signed completion without replaying the clip",
       context do
    {speech, _} = start_recovery_call(context)
    exhaust_recognition(speech)
    assert_receive {:test_recovery_playback, _, id}, 2_000
    assert_receive {:test_playback_in_flight, http}, 2_000
    assert {:ok, leg} = LegSupervisor.lookup(context.service_identity, "inbound-call-leg")
    {worker, _ref} = :sys.get_state(leg).playback_worker
    monitor = Process.monitor(worker)

    try do
      Process.exit(worker, :kill)
      assert_receive {:DOWN, ^monitor, :process, ^worker, :killed}
      refute_receive {:test_telephony_end_leg, _}, 250

      assert post_fixture(context, "call-playback-ended", %{
               "status" => "completed",
               "client_state" => Base.encode64(id)
             }).status == 200

      assert_receive {:test_telephony_end_leg, _}, 2_000
      refute_received {:test_recovery_playback, _, _}
      refute :sys.get_state(leg).commands_drained?
    after
      send(http, :release_playback)
    end
  end

  @tag initial_outcome: :ready, caller_recovery: true, command_mode: "blocked-playback"
  test "an ambiguous intent write consumes part of the acknowledgement budget", context do
    {speech, _} = start_recovery_call(context)
    TelephonyHarnessBackend.hold_next_journal_write(context.backend, self())
    exhaust_recognition(speech)
    assert_receive {:journal_write_in_flight, _writer, :announcement_requested}, 2_000
    assert_receive {:test_playback_in_flight, http}, 2_000

    try do
      assert {:ok, leg} = LegSupervisor.lookup(context.service_identity, "inbound-call-leg")
      assert Process.read_timer(:sys.get_state(leg).recovery.timer) <= 4_050
      assert_receive {:test_telephony_end_leg, _}, 5_000

      assert {:caller_recovery, :announcement_unknown, "recovery-" <> @incoming_leg_id} in TelephonyHarnessBackend.operations(
               context.backend
             )
    after
      send(http, :release_playback)
    end
  end

  for outcome <- [:rejected, :unknown] do
    @tag initial_outcome: :ready, caller_recovery: true, command_mode: "blocked-playback"
    test "carrier reports #{outcome} on the playback request", context do
      {speech, _} = start_recovery_call(context)
      exhaust_recognition(speech)
      assert_receive {:test_recovery_playback, _, id}, 2_000
      assert_receive {:test_playback_in_flight, http}, 2_000

      evidence =
        case unquote(outcome) do
          :rejected ->
            send(http, :reject_playback)
            :announcement_failed

          :unknown ->
            send(http, :unknown_playback)
            refute_receive {:test_telephony_end_leg, _}, 150

            assert post_fixture(context, "call-playback-ended", %{
                     "status" => "completed",
                     "client_state" => Base.encode64(id)
                   }).status == 200

            :announcement_completed
        end

      assert_receive {:test_telephony_end_leg, _}, 2_000

      assert {:caller_recovery, evidence, id} in TelephonyHarnessBackend.operations(
               context.backend
             )

      refute_received {:test_recovery_playback, _, _}
    end
  end

  for phase <- [:before_playback, :after_playback] do
    @tag initial_outcome: :ready, caller_recovery: true, command_mode: "blocked-playback"
    test "loss of the original leg owner #{phase} cannot recreate an effect owner", context do
      {speech, _} = start_recovery_call(context)
      assert {:ok, leg} = LegSupervisor.lookup(context.service_identity, "inbound-call-leg")

      if unquote(phase) == :before_playback,
        do: TelephonyHarnessBackend.hold_next_journal_write(context.backend, self())

      exhaust_recognition(speech)

      {operation, release} =
        case unquote(phase) do
          :before_playback ->
            assert_receive {:journal_write_in_flight, writer, :announcement_requested}, 2_000
            {writer, :finish_write}

          :after_playback ->
            assert_receive {:test_recovery_playback, _, _}, 2_000
            assert_receive {:test_playback_in_flight, http}, 2_000
            {http, :release_playback}
        end

      monitor = Process.monitor(leg)
      Process.exit(leg, :kill)
      assert_receive {:DOWN, ^monitor, :process, ^leg, :killed}, 2_000
      send(operation, release)
      # Registry may retain the dead pid until it processes its own DOWN.
      assert LegSupervisor.lookup(context.service_identity, "inbound-call-leg") in [
               {:ok, leg},
               {:error, :leg_not_found}
             ]

      refute_receive {:test_recovery_playback, _, _}, 150
      refute_received {:test_telephony_end_leg, _}

      refute Enum.any?(
               TelephonyHarnessBackend.operations(context.backend),
               &match?({:caller_recovery, :carrier_ended, _}, &1)
             )
    end
  end

  @tag initial_outcome: :ready, caller_recovery: true, command_mode: "blocked-end"
  test "an end observer lost after send permits one same-leg retry and retains uncertain drainage",
       context do
    {speech, _} = start_recovery_call(context)
    exhaust_recognition(speech)
    assert_receive {:test_recovery_playback, _, id}, 2_000
    assert {:ok, leg} = LegSupervisor.lookup(context.service_identity, "inbound-call-leg")

    assert post_fixture(context, "call-playback-ended", %{
             "status" => "completed",
             "client_state" => Base.encode64(id)
           }).status == 200

    assert_receive {:test_telephony_end_leg, request}, 2_000
    assert_receive {:test_telephony_end_pending, first_http}, 2_000

    try do
      {worker, _} = :sys.get_state(leg).end_worker
      Process.exit(worker, :kill)
      assert_receive {:test_telephony_end_leg, ^request}, 2_000
      assert_receive {:test_telephony_end_pending, retry_http}, 2_000
      send(retry_http, :accept_test_telephony_end)

      assert post_fixture(context, "call-hangup-incoming", %{"call_leg_id" => "inbound-call-leg"}).status ==
               200

      state = :sys.get_state(leg)
      assert state.carrier_ended?
      refute state.commands_drained?
      refute_received {:test_telephony_end_leg, _}
    after
      send(first_http, :accept_test_telephony_end)
    end
  end

  @tag initial_outcome: :ready, caller_recovery: true
  test "carrier playback failure ends the call without reporting a completed prompt", context do
    {speech, _} = start_recovery_call(context)
    exhaust_recognition(speech)
    assert_receive {:test_recovery_playback, _, id}, 2_000

    assert post_fixture(context, "call-playback-ended", %{
             "status" => "failed",
             "client_state" => Base.encode64(id)
           }).status == 200

    assert_receive {:test_telephony_end_leg, _}, 2_000
    operations = TelephonyHarnessBackend.operations(context.backend)
    assert {:caller_recovery, :announcement_failed, id} in operations
    refute {:caller_recovery, :announcement_completed, id} in operations
  end

  @tag initial_outcome: :ready, caller_recovery: true
  test "missing carrier playback completion still ends the same leg", context do
    {speech, _} = start_recovery_call(context)
    exhaust_recognition(speech)
    assert_receive {:test_recovery_playback, _, _}, 2_000
    assert_receive {:test_telephony_end_leg, request}, 7_000
    assert request.reason == :speech_to_text_unavailable

    assert post_fixture(context, "call-hangup-incoming", %{"call_leg_id" => "inbound-call-leg"}).status ==
             200

    assert Enum.any?(
             TelephonyHarnessBackend.operations(context.backend),
             &match?({:caller_recovery, :carrier_ended, _}, &1)
           )
  end

  @tag initial_outcome: :ready, caller_recovery: true
  test "caller hangup while a recovery recording plays retires the announcement", context do
    {speech, _} = start_recovery_call(context)
    exhaust_recognition(speech)
    assert_receive {:test_recovery_playback, _, _}, 2_000
    assert {:ok, leg} = LegSupervisor.lookup(context.service_identity, "inbound-call-leg")
    ref = Process.monitor(leg)

    assert post_fixture(context, "call-hangup-incoming", %{"call_leg_id" => "inbound-call-leg"}).status ==
             200

    assert_receive {:DOWN, ^ref, :process, ^leg, :normal}, 2_000
    refute_received {:test_telephony_end_leg, _}
  end

  @tag initial_outcome: :ready, caller_recovery: true
  test "only failure from the current media process and room binding starts carrier recovery",
       context do
    {_speech, socket, voice} = start_recovery_media(context)
    assert {:ok, leg} = LegSupervisor.lookup(context.service_identity, "inbound-call-leg")

    %{caller_media: {media, monitor, true}, incoming_identity: %{binding: binding}} =
      :sys.get_state(leg)

    retired = start_supervised!({Agent, fn -> :retired end}, restart: :temporary)
    retired_monitor = Process.monitor(retired)
    Agent.stop(retired)
    assert_receive {:DOWN, ^retired_monitor, :process, ^retired, :normal}

    send(leg, {:caller_stream_stopped, retired, "inbound-stream"})
    send(leg, {:caller_stream_stopped, socket, "retired-stream"})
    send(leg, {:caller_media_eligible, retired, false})
    send(leg, {:caller_media_failed, retired, binding, :agent_unavailable})
    send(leg, {:DOWN, retired_monitor, :process, retired, :killed})

    for stale <- [
          %{binding | incarnation_id: "retired-room"},
          %{binding | client_state_leg_id: "retired-leg"}
        ] do
      send(leg, {:caller_media_failed, media, stale, :agent_unavailable})
    end

    state = :sys.get_state(leg)
    assert state.caller_media == {media, monitor, true}
    assert is_nil(state.recovery_journal)
    refute_received {:test_recovery_playback, _, _}

    TestTextToSpeechTransport.disconnect(voice, :session_failed)
    assert_receive {:test_recovery_playback, "inbound-call-control", id}, 2_000

    assert {:caller_recovery_reason, :agent_unavailable, id} in TelephonyHarnessBackend.operations(
             context.backend
           )
  end

  for departure <- [:stream_stop, :stale_transfer_preparation] do
    @tag initial_outcome: :ready, caller_recovery: true
    test "an established carrier leg skips fallback on #{departure}", context do
      {_speech, socket} = start_recovery_call(context)
      assert {:ok, leg} = LegSupervisor.lookup(context.service_identity, "inbound-call-leg")
      %{caller_media: {media, _, true}} = :sys.get_state(leg)
      monitor = Process.monitor(media)

      case unquote(departure) do
        :stream_stop ->
          stop = %{
            "event" => "stop",
            "stream_id" => "inbound-stream",
            "stop" => %{"call_control_id" => "inbound-call-control"}
          }

          assert {:ok, _} = TestTelephonySocket.input(socket, {JSON.encode!(stop), opcode: :text})
          # Dispatch from the socket and take its leg barrier before simulating a
          # media crash in the interval between the stop frame and socket closure.
          assert is_nil(
                   TestTelephonySocket.run(socket, fn -> :sys.get_state(leg).caller_media end)
                 )

          Process.exit(media, :kill)
          assert_receive {:DOWN, ^monitor, :process, ^media, :killed}, 2_000

        :stale_transfer_preparation ->
          attachment = :sys.get_state(media).attachment

          send(
            media,
            {:vxpipe_transfer_pending, attachment.room_monitor, attachment.room_authority,
             "preparing-human-transfer"}
          )

          # A new-connection hold is stale on the already committed caller output.
          assert_receive {:DOWN, ^monitor, :process, ^media, :shutdown}, 2_000
      end

      assert post_fixture(context, "call-hangup-incoming", %{"call_leg_id" => "inbound-call-leg"}).status ==
               200

      refute_received {:test_recovery_playback, _, _}
      refute_received {:test_transfer_announcement, _, _}
      refute_received {:test_linked_dial, _}
    end
  end

  @tag initial_outcome: :ready, caller_recovery: true, command_mode: "blocked-end"
  test "a media failure arriving after room shutdown cannot reopen the closing leg", context do
    start_recovery_call(context)
    assert {:ok, leg} = LegSupervisor.lookup(context.service_identity, "inbound-call-leg")

    %{caller_media: {media, _, true}, incoming_identity: %{binding: binding}} =
      :sys.get_state(leg)

    stop_transfer_room!(context.plan)
    assert_receive {:test_telephony_end_pending, worker}, 2_000

    try do
      send(leg, {:caller_media_failed, media, binding, :agent_unavailable})
      state = :sys.get_state(leg)
      assert state.room_closed?
      assert state.status == :closing
      assert is_nil(state.recovery_journal)
      refute_received {:test_recovery_playback, _, _}
      refute_received {:test_linked_dial, _}
    after
      send(worker, :accept_test_telephony_end)
    end
  end

  for loss <- [:room_shutdown, :platform_hangup, :no_key_pressed] do
    @tag initial_outcome: :ready, caller_recovery: true
    test "carrier playback observes #{loss} after taking ownership", context do
      {speech, _} = start_recovery_call(context)
      exhaust_recognition(speech)
      assert_receive {:test_recovery_playback, _, command_id}, 2_000

      [{room, _}] =
        Registry.lookup(
          Vxpipe.CallEngine.RoomRegistry,
          {context.plan.tenant_id, context.plan.room_id}
        )

      monitor = Process.monitor(room)

      case unquote(loss) do
        :room_shutdown ->
          stop_room(context.plan.tenant_id, context.plan.room_id)

        :no_key_pressed ->
          GenServer.stop(room, {:shutdown, :no_key_pressed})

        :platform_hangup ->
          call = TelephonyHarnessBackend.claim(context.backend).call

          assert :ok =
                   Vxpipe.CallEngine.hangup_call(
                     call.tenant_key,
                     call.room_id,
                     call.incarnation_id
                   )
      end

      assert_receive {:DOWN, ^monitor, :process, ^room, _reason}, 2_000

      if unquote(loss) == :room_shutdown do
        refute_received {:test_telephony_end_leg, _}

        assert post_fixture(context, "call-playback-ended", %{
                 "status" => "completed",
                 "client_state" => Base.encode64(command_id)
               }).status == 200
      end

      assert_receive {:test_telephony_end_leg, _}, 2_000
    end
  end

  @tag initial_outcome: :ready, caller_recovery: true
  test "a busy leg cannot stall media teardown or lose the queued failure", context do
    {speech, _} = start_recovery_call(context)
    assert {:ok, leg} = LegSupervisor.lookup(context.service_identity, "inbound-call-leg")

    [{media, _}] =
      Registry.lookup(Vxpipe.Gateway.Media.Registry, {:telephony_media_session, @incoming_leg_id})

    monitor = Process.monitor(media)
    :ok = :sys.suspend(leg)

    try do
      exhaust_recognition(speech)
      assert_receive {:DOWN, ^monitor, :process, ^media, :media_unavailable}, 1_000
    after
      :sys.resume(leg)
    end

    assert_receive {:test_recovery_playback, _, _}, 2_000
  end

  for outcome <- [:ready, :model, :readiness, :max_duration, :disconnected] do
    @tag initial_outcome: outcome
    test "initial phone startup handles #{outcome} under its original clocks", context do
      outcome = context.initial_outcome
      assert post_fixture(context, "call-initiated-incoming").status == 200
      assert_receive {:test_telephony_answer, answer}, 2_000
      assert post_fixture(context, "call-answered-incoming").status == 200
      assert_receive {:test_call_lifecycle_timer_scheduled, maximum_timer, 60_000}
      assert_receive {:test_call_lifecycle_timer_scheduled, readiness_timer, 30_000}

      [{authority, _}] =
        Registry.lookup(
          Vxpipe.CallEngine.RoomRegistry,
          {context.plan.tenant_id, context.plan.room_id}
        )

      room_monitor = Process.monitor(authority)

      transport =
        start_supervised!(
          Supervisor.child_spec({TestTelephonySocket, observer: self()}, restart: :temporary),
          id: :initial_phone_socket
        )

      transport_monitor = Process.monitor(transport)

      assert {:ok, _binding, _socket} =
               TestTelephonySocket.open(transport, TelephonyMediaSocket, fn ->
                 TelnyxFixture.open_media(context.endpoint, answer.media_url, %{
                   "call_control_id" => "inbound-call-control",
                   "call_session_id" => "inbound-call-session",
                   "client_state" => ClientState.encode(@incoming_leg_id),
                   "from" => "+15550001001",
                   "stream_id" => "inbound-stream",
                   "to" => "+15550001000"
                 })
               end)

      if outcome in [:max_duration, :disconnected] do
        refute_receive {:test_phone_output, ^transport, _}, 150
      else
        assert_phone_wait(transport, System.monotonic_time(:millisecond) + 2_000)
      end

      assert Vxpipe.CallEngine.RoomAuthority.input_admission(
               context.plan.tenant_id,
               context.plan.room_id
             ) == :opening_audio

      refute_receive {:test_call_lifecycle_timer_cancelled, ^readiness_timer}
      refute_receive {:test_call_lifecycle_timer_scheduled, _, 15_000}

      assert_receive {:test_stt_transport_started, speech, _}, 2_000

      TestSpeechToTextTransport.deliver(
        speech,
        ~s({"type":"Connected","request_id":"phone-speech-ready","sequence_id":0})
      )

      assert_receive {:test_agent_runtime_model_preparing, preparer}, 2_000
      preparation_monitor = Process.monitor(preparer)

      case outcome do
        :ready ->
          send(preparer, :release_test_agent_runtime_model)
          assert_receive {:test_tts_transport_started, voice, _}, 2_000

          TestTextToSpeechTransport.deliver_control(
            voice,
            ~s({"type":"Connected","request_id":"phone-voice-ready"})
          )

          assert_phone_wait(transport, System.monotonic_time(:millisecond) + 2_000)
          refute_receive {:test_call_lifecycle_timer_cancelled, ^readiness_timer}

          Vxpipe.CallEngine.TestCallStartup.await_open(context.plan)
          assert_receive {:test_call_lifecycle_timer_cancelled, ^readiness_timer}, 2_000
          refute_receive {:test_call_lifecycle_timer_cancelled, ^maximum_timer}
          refute_receive {:test_tts_transport_started, _, _}
          refute_receive {:test_stt_transport_started, _, _}
          assert_caller_audio(speech, transport)

        :model ->
          send(preparer, :release_test_agent_runtime_model)

        :readiness ->
          Vxpipe.CallEngine.TestCallLifecycleTimer.fire(readiness_timer)

        :max_duration ->
          Vxpipe.CallEngine.TestCallLifecycleTimer.fire(maximum_timer)

        :disconnected ->
          stop_supervised!(:initial_phone_socket)
      end

      if outcome != :ready do
        assert_receive {:DOWN, ^room_monitor, :process, ^authority, _}, 2_000
        assert_receive {:DOWN, ^preparation_monitor, :process, ^preparer, _}, 2_000
        assert_receive {:DOWN, ^transport_monitor, :process, ^transport, _}, 2_000
        assert_receive {:test_telephony_end_leg, request}, 2_000
        assert request.leg.leg_id == @incoming_leg_id
        assert request.reason == :room_ended
        refute_receive {:test_telephony_end_leg, _duplicate}
        refute_receive {:test_tts_transport_started, _, _}
        refute_receive {:test_call_lifecycle_timer_scheduled, _, 15_000}
      end
    end
  end

  for outcome <- [:readiness, :max_duration] do
    @tag initial_outcome: outcome
    test "initial phone #{outcome} ends the answered leg before a media socket connects",
         context do
      assert post_fixture(context, "call-initiated-incoming").status == 200
      assert_receive {:test_telephony_answer, _answer}, 2_000
      assert post_fixture(context, "call-answered-incoming").status == 200

      assert {:ok, leg} = LegSupervisor.lookup(context.service_identity, "inbound-call-leg")

      monitor = Process.monitor(leg)
      assert_receive {:test_call_lifecycle_timer_scheduled, maximum_timer, 60_000}
      assert_receive {:test_call_lifecycle_timer_scheduled, readiness_timer, 30_000}
      refute_received {:test_agent_runtime_model_preparing, _}

      case unquote(outcome) do
        :readiness -> Vxpipe.CallEngine.TestCallLifecycleTimer.fire(readiness_timer)
        :max_duration -> Vxpipe.CallEngine.TestCallLifecycleTimer.fire(maximum_timer)
      end

      assert_receive {:test_telephony_end_leg, request}, 2_000
      assert request.leg.leg_id == @incoming_leg_id
      assert request.reason == :room_ended
      refute_received {:DOWN, ^monitor, :process, ^leg, _}

      assert post_fixture(context, "call-hangup-incoming", %{"call_leg_id" => "inbound-call-leg"}).status ==
               200

      assert_receive {:DOWN, ^monitor, :process, ^leg, _}, 2_000
      refute_receive {:test_telephony_end_leg, _duplicate}
      refute_receive {:test_tts_transport_started, _, _}
    end
  end

  defp assert_phone_wait(transport, deadline) do
    receive do
      {:test_phone_output, ^transport, output} ->
        case JSON.decode!(output) do
          %{"event" => "media", "media" => %{"payload" => payload}} ->
            assert byte_size(Base.decode64!(payload)) > 0

          _control ->
            assert_phone_wait(transport, deadline)
        end
    after
      max(deadline - System.monotonic_time(:millisecond), 0) ->
        flunk("missing phone setup waiting")
    end
  end

  for {mode, loss} <- [
        {:defaults, nil},
        {:custom_url, nil},
        {:silent_all, nil},
        {:custom_url, :destination},
        {:silent_all, :cue}
      ] do
    @tag transfer_wait_mode: mode, phone_loss: loss
    test "runs one signed inbound call through private press-1 phone transfer after storage loss with #{mode} waits #{loss || :ready}",
         context do
      incoming = post_fixture(context, "call-initiated-incoming")
      assert incoming.status == 200
      assert post_fixture(context, "call-answered-incoming").status == 200

      assert_receive {:test_telephony_answer, answer}, 2_000
      refute_receive {:test_telephony_answer, _duplicate}

      duplicate = post_fixture(context, "call-initiated-incoming")
      assert duplicate.status == 200
      refute_receive {:test_telephony_answer, _duplicate}

      :ok = TelephonyHarnessBackend.make_storage_unavailable(context.backend)

      answered = post_fixture(context, "call-answered-incoming")
      assert answered.status == 200

      inbound_transport =
        start_supervised!({TestTelephonySocket, observer: self()}, id: :incoming_socket)

      outbound_transport =
        start_supervised!({TestTelephonySocket, observer: self()}, id: :outgoing_socket)

      assert {:ok, inbound_binding, inbound_socket} =
               TestTelephonySocket.open(inbound_transport, TelephonyMediaSocket, fn ->
                 TelnyxFixture.open_media(context.endpoint, answer.media_url, %{
                   "call_control_id" => "inbound-call-control",
                   "call_session_id" => "inbound-call-session",
                   "client_state" => ClientState.encode(@incoming_leg_id),
                   "from" => "+15550001001",
                   "stream_id" => "inbound-stream",
                   "to" => "+15550001000"
                 })
               end)

      assert inbound_binding.client_state_leg_id == @incoming_leg_id

      assert {:ok, %{attachment: %{admission: :main}}} =
               MediaSupervisor.snapshot(@incoming_leg_id)

      assert_receive {:test_stt_transport_started, stt_transport, _connection}, 2_000

      TestSpeechToTextTransport.deliver(
        stt_transport,
        ~s({"type":"Connected","request_id":"request-telnyx-harness","sequence_id":0})
      )

      assert_receive {:test_tts_transport_started, source_tts, _connection}, 2_000

      TestTextToSpeechTransport.deliver_control(
        source_tts,
        ~s({"type":"Connected","request_id":"source-ready"})
      )

      begin_transfer(stt_transport, inbound_transport, context.plan)

      assert_receive {:test_tts_transport_started, briefing_tts, _connection}, 2_000

      refute_received {:test_telephony_dial, _}

      TestTextToSpeechTransport.deliver_control(
        briefing_tts,
        ~s({"type":"Connected","request_id":"briefing-ready"})
      )

      assert_receive {:test_telephony_dial, dial}, 2_000
      assert dial.leg_id == @outgoing_leg_id
      assert dial.to == "+15550001002"

      outgoing_client_state = ClientState.encode(@outgoing_leg_id)

      assert post_fixture(context, "call-initiated-outgoing", %{
               "client_state" => outgoing_client_state
             }).status == 200

      assert post_fixture(context, "call-initiated-outgoing", %{
               "client_state" => outgoing_client_state
             }).status == 200

      refute_receive {:test_telephony_dial, _duplicate}

      assert {:ok, outbound_binding, _outbound_socket} =
               TestTelephonySocket.open(outbound_transport, TelephonyMediaSocket, fn ->
                 TelnyxFixture.open_media(context.endpoint, dial.media_url, %{
                   "call_control_id" => "outbound-call-control",
                   "call_session_id" => "outbound-call-session",
                   "client_state" => outgoing_client_state,
                   "from" => "+15550001000",
                   "stream_id" => "outbound-stream",
                   "to" => "+15550001002"
                 })
               end)

      await_transfer_preparation(context.plan, System.monotonic_time(:millisecond) + 2_000)

      assert {:ok, _outbound_socket} =
               TestTelephonySocket.input(
                 outbound_transport,
                 {TelnyxFixture.body("media-dtmf", %{
                    "digit" => "1",
                    "stream_id" => "outbound-stream"
                  }), opcode: :text}
               )

      assert {:ok, %{attachment: %{admission: :transfer_preparation}}} =
               MediaSupervisor.snapshot(@outgoing_leg_id)

      reception = Map.fetch!(context.plan.participants, "reception")

      [{source_agent, _value}] =
        Registry.lookup(
          Vxpipe.CallEngine.RoomRegistry,
          {:participant_supervisor, context.plan.tenant_id, context.plan.room_id,
           reception.participant_id}
        )

      source_monitor = Process.monitor(source_agent)

      if context.transfer_wait_mode == :silent_all do
        Vxpipe.Gateway.PhoneHandoffAssertions.finish_private_briefing(
          outbound_transport,
          outbound_binding,
          fn -> finish_private_briefing(briefing_tts) end,
          fn ->
            TestTelephonySocket.input(
              outbound_transport,
              {TelnyxFixture.body("media-dtmf", %{
                 "digit" => "1",
                 "stream_id" => "outbound-stream",
                 "sequence_number" => 50
               }), opcode: :text}
            )
          end
        )
      else
        finish_private_briefing(briefing_tts)
      end

      assert {:ok, %{transfer_acceptance_ready?: true}} = await_transfer_state(:acceptance_ready)

      assert {:ok, _socket} =
               TestTelephonySocket.input(
                 outbound_transport,
                 {TelnyxFixture.body("media-dtmf", %{
                    "digit" => "1",
                    "stream_id" => "outbound-stream",
                    "sequence_number" => 100
                  }), opcode: :text}
               )

      assert_receive {:test_stt_transport_started, support_stt, _}, 2_000

      proof =
        Vxpipe.Gateway.PhoneHandoffAssertions.gate(
          :telnyx,
          context.plan,
          {context.transfer_wait_mode, context.phone_loss},
          inbound_transport,
          outbound_transport,
          stt_transport,
          support_stt,
          {@incoming_leg_id, @outgoing_leg_id}
        )

      if context.phone_loss do
        Vxpipe.Gateway.PhoneHandoffAssertions.recovery(proof, source_tts)
        refute_receive {:DOWN, ^source_monitor, :process, ^source_agent, _}, 0
      else
        assert_receive {:DOWN, ^source_monitor, :process, ^source_agent, _reason}, 2_000

        assert {:ok, %{attachment: %{admission: :main}}} = await_transfer_state(:main)

        caller = Map.fetch!(context.plan.participants, "caller")
        support = Map.fetch!(context.plan.participants, "human-support")

        assert {:ok, caller_snapshot} =
                 Vxpipe.CallEngine.participant_snapshot(
                   context.plan.tenant_id,
                   context.plan.room_id,
                   caller.participant_id
                 )

        assert {:ok, support_snapshot} =
                 Vxpipe.CallEngine.participant_snapshot(
                   context.plan.tenant_id,
                   context.plan.room_id,
                   support.participant_id
                 )

        assert caller_snapshot.state == :joined
        assert support_snapshot.state == :joined
        Vxpipe.Gateway.PhoneHandoffAssertions.conversation(proof)
      end

      claim_count =
        Enum.count(TelephonyHarnessBackend.operations(context.backend), fn
          {:claim_incoming, _event_id} -> true
          _operation -> false
        end)

      assert claim_count == 1
      assert inbound_socket.stream_id == "inbound-stream"
    end
  end

  defp post_fixture(context, name, replacements \\ %{}) do
    TelnyxFixture.post_event(
      context.endpoint,
      context.private_key,
      context.plan.tenant_id,
      name,
      replacements,
      @received_at
    )
  end

  defp begin_transfer(stt_transport, socket, plan) do
    Vxpipe.CallEngine.TestCallStartup.await_open(plan)
    assert_caller_audio(stt_transport, socket)
    request_transfer(stt_transport)
  end

  defp request_transfer(stt_transport) do
    TestSpeechToTextTransport.deliver(
      stt_transport,
      turn_message("StartOfTurn", 1, "Please connect me to human support.")
    )

    TestSpeechToTextTransport.deliver(
      stt_transport,
      turn_message("EndOfTurn", 2, "Please connect me to human support.", "model")
    )

    assert_receive {:test_agent_runtime_stream, source_provider, _request}, 2_000

    assert {:ok, transfer_call} =
             ToolCall.new(
               id: "phone-transfer",
               name: "transfer",
               arguments: %{
                 "destination" => "human-support",
                 "reason" => "Taylor is calling about order 17."
               }
             )

    assert {:ok, response} = ModelResponse.new(text: "", tool_calls: [transfer_call])
    send(source_provider, {:test_agent_runtime_response, {:ok, response}})
  end

  defp exhaust_recognition(speech) do
    GenServer.stop(speech, :normal)
    assert_receive {:scribe_started, replacement}, 2_000
    GenServer.stop(replacement, :normal)
  end

  defp start_recovery_call(context) do
    {speech, transport, _voice} = start_recovery_media(context)
    {speech, transport}
  end

  defp start_recovery_media(context) do
    assert post_fixture(context, "call-initiated-incoming").status == 200
    assert_receive {:test_telephony_answer, answer}, 2_000
    assert post_fixture(context, "call-answered-incoming").status == 200

    transport =
      start_supervised!(
        Supervisor.child_spec({TestTelephonySocket, observer: self()}, restart: :temporary)
      )

    assert {:ok, _binding, _socket} =
             TestTelephonySocket.open(transport, TelephonyMediaSocket, fn ->
               TelnyxFixture.open_media(context.endpoint, answer.media_url, %{
                 "call_control_id" => "inbound-call-control",
                 "call_session_id" => "inbound-call-session",
                 "client_state" => ClientState.encode(@incoming_leg_id),
                 "from" => "+15550001001",
                 "stream_id" => "inbound-stream",
                 "to" => "+15550001000"
               })
             end)

    assert_receive {:scribe_started, speech}, 2_000
    Vxpipe.CallEngine.TestElevenLabsScribeTransport.deliver(speech, {:ready, "qa-call"})
    assert_receive {:test_agent_runtime_model_preparing, preparer}, 2_000
    send(preparer, :release_test_agent_runtime_model)
    assert_receive {:test_tts_transport_started, voice, _}, 2_000

    TestTextToSpeechTransport.deliver_control(
      voice,
      ~s({"type":"Connected","request_id":"phone-voice-ready"})
    )

    Vxpipe.CallEngine.TestCallStartup.await_open(context.plan)
    {speech, transport, voice}
  end

  defp assert_caller_audio(stt_transport, socket) do
    payload = send_caller_audio(socket)
    assert_receive {:test_stt_audio, ^stt_transport, ^payload}, 2_000
  end

  defp send_caller_audio(socket) do
    encoder = Membrane.Opus.Encoder.Native.create(16_000, 1, 2_048, -1_000, 3_001)

    assert {:ok, payload} =
             Membrane.Opus.Encoder.Native.encode_packet(
               encoder,
               :binary.copy(<<0::16>>, 320),
               320
             )

    message = %{
      "event" => "media",
      "stream_id" => "inbound-stream",
      "sequence_number" => 2,
      "media" => %{
        "track" => "inbound",
        "chunk" => 1,
        "timestamp" => 0,
        "payload" => Base.encode64(payload)
      }
    }

    assert {:ok, _socket} =
             TestTelephonySocket.input(socket, {JSON.encode!(message), opcode: :text})

    payload
  end

  defp turn_message(event, sequence, transcript, trigger \\ nil) do
    message = %{
      "type" => "TurnInfo",
      "request_id" => "request-telnyx-harness",
      "sequence_id" => sequence,
      "event" => event,
      "turn_index" => 0,
      "audio_window_start" => 0.0,
      "audio_window_end" => 1.0,
      "transcript" => transcript,
      "words" => [],
      "end_of_turn_confidence" => 0.8
    }

    message = if trigger == nil, do: message, else: Map.put(message, "trigger", trigger)
    JSON.encode!(message)
  end

  defp finish_private_briefing(briefing_tts) do
    TestTextToSpeechTransport.deliver_control(
      briefing_tts,
      ~s({"type":"SpeechStarted","request_id":"req","speech_id":"private-briefing"})
    )

    TestTextToSpeechTransport.deliver_audio(
      briefing_tts,
      :binary.copy(<<1_000::little-signed-16>>, 960)
    )

    TestTextToSpeechTransport.deliver_control(
      briefing_tts,
      ~s({"type":"SpeechMetadata","request_id":"req","speech_id":"private-briefing"})
    )
  end

  # Owner termination and removal of its secondary webhook lookup key are asynchronous.
  defp await_carrier_leg_release(deadline) do
    key = {:scoped_telnyx, "voice-application-harness", "inbound-call-leg"}

    if Registry.lookup(Vxpipe.Gateway.Telephony.LegRegistry, key) != [] do
      assert System.monotonic_time(:millisecond) < deadline,
             "previous fixture still owns carrier leg"

      receive do
      after
        5 -> await_carrier_leg_release(deadline)
      end
    end
  end

  defp stop_transfer_room!(plan) do
    [{room, _}] = Registry.lookup(Vxpipe.CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
    monitor = Process.monitor(room)
    Process.exit(room, :shutdown)
    assert_receive {:DOWN, ^monitor, :process, ^room, _}, 2_000
  end

  defp stop_room(tenant_id, room_id) do
    case Registry.lookup(Vxpipe.CallEngine.RoomRegistry, {tenant_id, room_id}) do
      [{room, _value}] -> Process.exit(room, :shutdown)
      [] -> :ok
    end
  end

  defp await_transfer_state(expected) do
    await_transfer_state(expected, System.monotonic_time(:millisecond) + 2_000)
  end

  defp await_transfer_state(expected, deadline) do
    result = MediaSupervisor.snapshot(@outgoing_leg_id)

    ready? =
      case {expected, result} do
        {:main, {:ok, %{attachment: %{admission: :main}}}} -> true
        {:acceptance_ready, {:ok, %{transfer_acceptance_ready?: true}}} -> true
        _pending -> false
      end

    if ready? or System.monotonic_time(:millisecond) >= deadline do
      result
    else
      receive do
      after
        10 -> await_transfer_state(expected, deadline)
      end
    end
  end

  defp await_transfer_preparation(plan, deadline) do
    [{authority, _value}] =
      Registry.lookup(Vxpipe.CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})

    case :sys.get_state(authority).pending_participant_transfer do
      %{preparation: preparation} when not is_nil(preparation) ->
        :ok

      _pending ->
        assert System.monotonic_time(:millisecond) < deadline,
               "transfer preparation did not finish after private text-to-speech became ready"

        receive do
        after
          10 -> await_transfer_preparation(plan, deadline)
        end
    end
  end
end
