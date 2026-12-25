defmodule Vxpipe.Console.Integration.LiveTelephonyTest do
  use ExUnit.Case, async: false
  @moduletag :capture_log

  alias Vxpipe.Calls
  alias Vxpipe.Calls.TelephonyServices
  alias Vxpipe.CallEngine
  alias Vxpipe.Console.Test.ConfiguredTelephonyFixture
  alias Vxpipe.Console.Test.PublicTelephonyEndpoint

  alias Vxpipe.Console.Test.{
    LiveTelephonyAdapter,
    LiveTelephonyCallCleanup,
    LiveTelephonyPeer,
    LiveTelephonyPeerSocket,
    LiveTelephonyTransferModel
  }

  alias Vxpipe.Gateway.HTTP.Endpoint
  alias Vxpipe.Gateway.Telephony.MediaSupervisor

  alias Vxpipe.Persistence.{
    ArchiveStore,
    FlowStore,
    CallStore,
    CredentialKeyring,
    CredentialStore,
    InspectionStore,
    ProviderCredentialStore,
    Repo,
    TelephonyServiceStore,
    UsageStore
  }

  setup_all do
    # Test-supervised children stop before on_exit callbacks. The case supervisor
    # keeps this handle collector available throughout each test's teardown.
    tracker = start_supervised!({LiveTelephonyCallCleanup, name: LiveTelephonyCallCleanup})
    %{carrier_cleanup: tracker}
  end

  setup context do
    if is_nil(Process.whereis(Repo)), do: start_supervised!(Repo)

    # The sandbox reclaims an owner's connection after its ownership timeout (two minutes by
    # default); long sessions need it for as long as the test may run.
    owner =
      Ecto.Adapters.SQL.Sandbox.start_owner!(Repo,
        shared: true,
        ownership_timeout: max(Map.get(context, :timeout, 60_000), 120_000)
      )

    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(owner) end)
    {:ok, keyring} = CredentialKeyring.new("test", %{"test" => :crypto.strong_rand_bytes(32)})
    private = [repo: Repo, keyring: keyring]

    options = [
      credential_repository: {CredentialStore, Repo},
      provider_credential_repository: {ProviderCredentialStore, private},
      telephony_service_repository: {TelephonyServiceStore, private},
      flow_repository: {FlowStore, Repo},
      call_repository: {CallStore, Repo},
      archive_repository: {ArchiveStore, Repo},
      inspection_repository: {InspectionStore, Repo},
      usage_repository: {UsageStore, Repo},
      registries: %{host_tools: %{}}
    ]

    options =
      if context[:live_providers] || context[:live_sip_mixed] do
        options
      else
        Keyword.put(options, :number_reader, &synthetic_inventory/2)
      end

    %{options: options}
  end

  # Telnyx carries every telephony test that is not about Twilio itself: its two numbers call
  # each other. The Twilio pairs run only when Twilio's own tests are selected (`live_twilio`).
  for {dialing, receiving, tags} <- [
        {"telnyx", "telnyx-b", [:live_telephony, :live_telephony_telnyx]},
        {"twilio", "telnyx", [:live_twilio, :live_telephony_twilio]},
        {"telnyx", "twilio", [:live_twilio, :live_telephony_twilio_receive]}
      ] do
    @dialing dialing
    @receiving receiving
    @tag :live_providers
    for tag <- tags, do: @tag(tag)
    @tag timeout: 90_000
    test "#{dialing} to #{receiving} carries both remote greetings and closes both rooms",
         context do
      if "twilio" in [@dialing, @receiving], do: require_twilio!()
      fixture = live_fixture(context)
      pair = ConfiguredTelephonyFixture.publish(fixture, @dialing, @receiving)

      try do
        outgoing = submit(fixture, pair.outgoing, pair.to)

        incoming =
          await("incoming room", 20_000, fn ->
            assert {:ok, page} = Calls.list_calls(fixture.principal, fixture.options)
            Enum.find(page.calls, &(&1.flow_id == pair.incoming.flow_id))
          end)

        assert {:ok, incoming} =
                 Calls.fetch_call(fixture.tenant.key, incoming.id, fixture.options)

        try do
          await("reciprocal remote audio transcripts", 25_000, fn ->
            remote_phrase?(fixture, outgoing, "bravo") and
              remote_phrase?(fixture, incoming, "alpha")
          end)
        rescue
          error in ExUnit.AssertionError ->
            diagnose_media(fixture, outgoing, "outgoing")
            diagnose_media(fixture, incoming, "incoming")
            reraise error, __STACKTRACE__
        end

        first_monitor = monitor_call(fixture, outgoing)
        second_monitor = monitor_call(fixture, incoming)

        stop_room(fixture.tenant.key, outgoing.room_id)
        assert_receive {:DOWN, ^first_monitor, :process, _room, _reason}, 5_000
        assert_receive {:DOWN, ^second_monitor, :process, _room, _reason}, 10_000

        await("durable closure of both calls", 10_000, fn ->
          ended?(fixture, outgoing.id) and ended?(fixture, incoming.id)
        end)

        assert {:ok, final} = Calls.fetch_call(fixture.tenant.key, outgoing.id, fixture.options)
        assert final.outgoing_outcome == :answered
        assert %DateTime{} = final.dial_submitted_at
        assert %DateTime{} = final.answered_at
        assert %DateTime{} = final.dial_ended_at

        IO.puts(
          "Live #{@dialing} -> #{@receiving}: signed carrier ingress; reciprocal remote phrases; both rooms ended; outgoing outcome answered"
        )

        IO.puts("Live webhook failure counts: #{inspect(webhook_failure_counts([]))}")
      after
        cleanup(fixture.tenant.key)
      end
    end
  end

  @tag :live_providers
  @tag :live_telephony_playback_retry
  @tag timeout: 90_000
  test "a repeat of a completed carrier playback command does not play a second callback",
       context do
    {fixture, pair, wire} = caller_recovery_fixture(context)

    try do
      outgoing = submit(fixture, pair.outgoing, pair.to)
      incoming = await_incoming_call(fixture, pair.incoming)
      assert_receive {:scribe_started, speech}, 10_000
      wire.deliver(speech, {:ready, "carrier-playback-probe"})

      await("far leg hears the greeting", 15_000, fn ->
        remote_phrase?(fixture, outgoing, "bravo")
      end)

      {:ok, snapshot} =
        TelephonyServices.resolve(fixture.tenant.key, "live-telnyx", fixture.options)

      {:ok, service} =
        Vxpipe.Gateway.Telephony.ConfiguredService.from_snapshot(
          snapshot,
          fixture.settings.public_url
        )

      call = Repo.get_by!(Vxpipe.Persistence.Schema.Call, public_id: incoming.id)
      leg = Repo.get_by!(Vxpipe.Persistence.Schema.TelephonyLeg, call_id: call.id)

      {:ok, owner} =
        Vxpipe.Gateway.Telephony.LegSupervisor.lookup(service.identity, leg.provider_call_leg_id)

      observe_carrier_playback(owner)

      original = "recovery-" <> Ecto.UUID.generate()
      control = "recovery-" <> Ecto.UUID.generate()

      play = fn id ->
        assert {:ok, %{status: :accepted}} =
                 service.adapter.play_recovery_prompt(
                   service.adapter_options,
                   leg.provider_call_control_id,
                   id
                 )
      end

      play.(original)
      assert_receive {:carrier_playback, ^original, first_event, :completed}, 10_000

      await("far leg hears the callback", 6_000, fn ->
        remote_phrase?(fixture, outgoing, "audio connection") or
          remote_phrase?(fixture, outgoing, "call back") or
          remote_phrase?(fixture, outgoing, "callback")
      end)

      play.(original)
      # Allow the full clip and callback delivery. A redelivered webhook keeps its event ID.
      refute_another_playback(original, first_event, 6_000)
      play.(control)
      assert_receive {:carrier_playback, ^control, _, :completed}, 10_000
      refute_another_playback(original, first_event, 0)

      stop_room(fixture.tenant.key, outgoing.room_id)

      await("both carrier test calls end", 10_000, fn ->
        ended?(fixture, outgoing.id) and ended?(fixture, incoming.id)
      end)
    after
      cleanup(fixture.tenant.key)
    end
  end

  defp caller_recovery_fixture(context) do
    wire = Vxpipe.CallEngine.TestElevenLabsScribeTransport

    speech_runtime = [
      speech_to_text: [
        providers: %{
          Vxpipe.Providers.ElevenLabs.STTSession => [
            wire_module: wire,
            wire_options: [observer: self()]
          ]
        }
      ]
    ]

    fixture =
      live_fixture(%{
        context
        | options: Keyword.put(context.options, :speech_runtime, speech_runtime)
      })

    pair = ConfiguredTelephonyFixture.publish_caller_recovery(fixture)
    {fixture, pair, wire}
  end

  defp refute_another_playback(command, first_event, timeout) do
    receive do
      {:carrier_playback, ^command, event, _} when event != first_event ->
        flunk("the retried command produced another carrier playback event")
    after
      timeout -> :ok
    end
  end

  defp observe_carrier_playback(owner) do
    listener = self()

    :ok =
      :sys.install(
        owner,
        {make_ref(),
         fn
           state,
           {:in, {:"$gen_call", _, {:event, %{kind: :recovery_playback_ended} = event}}},
           _ ->
             send(
               listener,
               {:carrier_playback, event.playback_id, event.provider_event_id,
                event.playback_outcome}
             )

             state

           state, _, _ ->
             state
         end, nil}
      )
  end

  @tag :live_providers
  @tag :live_telephony_caller_recovery
  @tag timeout: 90_000
  test "a live Telnyx caller receives carrier callback playback after recognition fails",
       context do
    {fixture, pair, wire} = caller_recovery_fixture(context)

    try do
      outgoing = submit(fixture, pair.outgoing, pair.to)
      incoming = await_incoming_call(fixture, pair.incoming)
      assert_receive {:scribe_started, speech}, 10_000
      wire.deliver(speech, {:ready, "carrier-recovery-test"})

      await("caller hears the room greeting", 15_000, fn ->
        remote_phrase?(fixture, outgoing, "bravo")
      end)

      GenServer.stop(speech, :normal)
      assert_receive {:scribe_started, replacement}, 5_000
      wire.deliver(replacement, {:ready, "carrier-recovery-replacement"})

      await("far leg transcribes the repeat prompt", 14_000, fn ->
        remote_phrase?(fixture, outgoing, "repeat")
      end)

      GenServer.stop(replacement, :normal)

      await("signed Telnyx playback completion and carrier hangup", 20_000, fn ->
        leg =
          Repo.get_by(Vxpipe.Persistence.Schema.TelephonyLeg,
            call_id: Repo.get_by!(Vxpipe.Persistence.Schema.Call, public_id: incoming.id).id
          )

        leg.state == "ended" and Map.has_key?(leg.recovery, "announcement_completed") and
          Map.has_key?(leg.recovery, "carrier_ended")
      end)

      await("both call rooms reach terminal state", 15_000, fn ->
        ended?(fixture, outgoing.id) and ended?(fixture, incoming.id)
      end)
    after
      cleanup(fixture.tenant.key)
    end
  end

  @tag :live_providers
  @tag :live_telephony_recovery_elevenlabs
  @tag timeout: 90_000
  test "a Telnyx caller keeps the same phone leg while live Scribe is replaced", context do
    fixture = live_fixture(context)

    pair =
      ConfiguredTelephonyFixture.publish_caller_recovery(
        fixture,
        System.fetch_env!("ELEVENLABS_API_KEY"),
        true
      )

    try do
      outgoing = submit(fixture, pair.outgoing, pair.to)
      incoming = await_incoming_call(fixture, pair.incoming)

      await("far leg transcribes the initial greeting", 15_000, fn ->
        remote_phrase?(fixture, outgoing, "bravo")
      end)

      [{room, _}] =
        Registry.lookup(CallEngine.RoomRegistry, {fixture.tenant.key, incoming.room_id})

      [{connection_id, connection}] =
        Enum.filter(:sys.get_state(room).connections, fn {_id, connection} ->
          connection.role == :human
        end)

      disconnect_live_scribe(connection)

      await("fresh live Scribe is ready on the same Telnyx connection", 8_000, fn ->
        assert {:ok, facts} =
                 Calls.fetch_call_facts(fixture.principal, incoming.id, fixture.options)

        Enum.any?(facts, fn fact ->
          fact.kind == :caller_speech_recovery and fact.connection_id == connection_id and
            fact.payload["phase"] == "recognizer_ready" and
            fact.payload["replacement_generation"] != fact.payload["source_generation"]
        end)
      end)

      await("far leg hears the repeat prompt", 12_000, fn ->
        remote_phrase?(fixture, outgoing, "repeat")
      end)

      agent = Map.fetch!(incoming.plan.participants, "assistant")

      [{voice, _}] =
        Registry.lookup(
          CallEngine.RoomRegistry,
          {:text_to_speech, incoming.incarnation_id, agent.participant_id}
        )

      # Reproduce the session-closed notification observed on the QA handset.
      send(voice, {:vxpipe_speech_closed, :sys.get_state(voice).session, :session_failed})

      await(
        "carrier plays the callback and ends the caller leg after agent voice loss",
        20_000,
        fn ->
          handset_leg_evidence(incoming, "announcement_completed") and
            handset_leg_evidence(incoming, "carrier_ended")
        end
      )
    after
      cleanup(fixture.tenant.key)
    end
  end

  @tag :live_providers
  @tag :live_telephony_automated_recovery_transfer
  @tag timeout: 150_000
  test "machine caller and destination exchange speech across a recovered carrier bridge",
       context do
    start_supervised!({Registry, keys: :unique, name: LiveTelephonyPeerSocket.Registry})
    fixture = live_fixture(context, LiveTelephonyPeerSocket)

    pair =
      ConfiguredTelephonyFixture.publish_automated_recovery(
        fixture,
        System.fetch_env!("ELEVENLABS_API_KEY")
      )

    caller = submit(fixture, pair.outgoing, pair.to)
    incoming = await_incoming_call(fixture, pair.incoming)
    binding = await_peer_binding(fixture, incoming, "human")

    await("caller hears original greeting", 20_000, fn ->
      remote_phrase?(fixture, caller, "ready for the test")
    end)

    [{media, _}] =
      Registry.lookup(
        Vxpipe.Gateway.Media.Registry,
        {:telephony_media_session, binding.client_state_leg_id}
      )

    Process.exit(media, :kill)

    await("carrier confirms linked bridge", 26_000, fn ->
      handset_leg_evidence(incoming, "transfer_bridged")
    end)

    destination = await_incoming_call(fixture, pair.destination)

    caller_binding = await_peer_binding(fixture, caller, "human")
    destination_binding = await_peer_binding(fixture, destination, "human")
    {:ok, machine_caller} = LiveTelephonyPeer.new(fixture, caller, caller_binding)
    {:ok, machine_destination} = LiveTelephonyPeer.new(fixture, destination, destination_binding)

    try do
      assert :ok = LiveTelephonyPeer.play_probe(machine_caller, :transfer)

      await("destination hears caller's probe", 15_000, fn ->
        remote_phrase?(fixture, destination, "connect you")
      end)

      assert :ok = LiveTelephonyPeer.play_probe(machine_destination, :callback)

      await("caller hears destination's probe", 15_000, fn ->
        remote_phrase?(fixture, caller, "call back")
      end)
    after
      print_heard(fixture, caller, "machine caller")
      print_heard(fixture, destination, "recovery destination")
    end

    assert :ok = LiveTelephonyPeer.hangup(machine_caller)

    try do
      await("both carrier attempts settle", 20_000, fn ->
        transfer_settled?(incoming, binding, :answered)
      end)
    after
      alias Vxpipe.Persistence.Schema.{Call, TelephonyLeg, UsageObservation}
      call = Repo.get_by!(Call, public_id: incoming.id)
      legs = Repo.all_by(TelephonyLeg, call_id: call.id)
      usage = Repo.all_by(UsageObservation, call_id: call.id, capability: :telephony)

      IO.inspect(
        %{
          state: call.state,
          managed: call.gateway_cleanup_required,
          cleanup_complete: not is_nil(call.gateway_cleanup_completed_at),
          legs: Enum.map(legs, &{&1.state, Map.keys(&1.recovery || %{})}),
          usage:
            Enum.map(
              usage,
              &{&1.attempt_id == binding.client_state_leg_id, &1.outcome,
               &1.provider["session_id"] == binding.provider_call_session_id}
            )
        },
        label: "Automated transfer terminal evidence"
      )
    end
  end

  # Run only in a coordinated handset window. The ordinary provider suite
  # must never wait for a person to place a call.
  @tag :integration
  @handset_window System.get_env("VXPIPE_LIVE_HANDSET_WINDOW")
  unless @handset_window in ["1", "repeat_and_transfer", "hangup_during_ring"] do
    @tag skip: "requires a coordinated handset window"
  end

  @tag :live_telephony_handset_recovery_transfer
  @tag timeout: 300_000
  test "a handset caller reaches the controlled destination or receives the callback recording",
       context do
    start_supervised!({Registry, keys: :unique, name: LiveTelephonyPeerSocket.Registry})
    fixture = live_fixture(context, LiveTelephonyPeerSocket)

    reception =
      ConfiguredTelephonyFixture.publish_handset_recovery(
        fixture,
        System.fetch_env!("ELEVENLABS_API_KEY")
      )

    suffix = String.slice(Map.fetch!(fixture.settings.numbers, "telnyx"), -4, 4)

    try do
      outcomes =
        case @handset_window do
          "repeat_and_transfer" -> [:answered]
          "hangup_during_ring" -> [:abandoned]
          _ -> [:unanswered, :answered]
        end

      for outcome <- outcomes do
        destination =
          if outcome == :answered,
            do: ConfiguredTelephonyFixture.publish_handset_destination(fixture)

        IO.puts("Handset ready for #{outcome} on #{suffix}. Say transfer test.")

        incoming =
          await("handset caller confirms transfer test", 100_000, fn ->
            assert {:ok, page} = Calls.list_calls(fixture.principal, fixture.options)

            Enum.find_value(page.calls, fn candidate ->
              if candidate.flow_id == reception.flow_id and candidate.state == :running do
                {:ok, call} = Calls.fetch_call(fixture.tenant.key, candidate.id, fixture.options)
                if remote_phrase?(fixture, call, "transfer test"), do: call
              end
            end)
          end)

        binding = await_peer_binding(fixture, incoming, "human")

        if @handset_window == "repeat_and_transfer" do
          verify_handset_repeat(fixture, incoming, binding)
        end

        [{media, _}] =
          Registry.lookup(
            Vxpipe.Gateway.Media.Registry,
            {:telephony_media_session, binding.client_state_leg_id}
          )

        Process.exit(media, :kill)

        verify_handset_transfer(outcome, fixture, incoming, binding, destination)

        await("original caller leg is terminal", 10_000, fn ->
          handset_leg_evidence(incoming, "carrier_ended")
        end)

        await("managed cleanup and terminal usage for both transfer legs", 15_000, fn ->
          transfer_settled?(incoming, binding, outcome)
        end)

        if outcome == :abandoned do
          refute handset_leg_evidence(incoming, "transfer_bridged")
          refute handset_leg_evidence(incoming, "announcement_requested")
        end
      end
    after
      cleanup(fixture.tenant.key)
    end
  end

  defp verify_handset_transfer(:answered, fixture, incoming, binding, destination) do
    await("carrier confirms the linked bridge", 26_000, fn ->
      handset_leg_evidence(incoming, "transfer_bridged")
    end)

    destination_call = await_incoming_call(fixture, destination)

    await("destination hears caller through the bridge", 30_000, fn ->
      remote_phrase?(fixture, destination_call, "bridge test")
    end)

    {:ok, peer} = LiveTelephonyPeer.new(fixture, incoming, binding)
    assert :ok = LiveTelephonyPeer.hangup(peer)
  end

  defp verify_handset_transfer(:unanswered, _fixture, incoming, _binding, _destination) do
    await("callback announcement completes after unanswered dial", 40_000, fn ->
      handset_leg_evidence(incoming, "announcement_completed")
    end)

    assert handset_leg_evidence(incoming, "transfer_unanswered")
  end

  defp verify_handset_transfer(:abandoned, _fixture, incoming, binding, _destination) do
    call = Repo.get_by!(Vxpipe.Persistence.Schema.Call, public_id: incoming.id)

    await("Telnyx identifies the linked destination leg", 15_000, fn ->
      leg =
        Repo.get_by!(Vxpipe.Persistence.Schema.TelephonyLeg,
          call_id: call.id,
          provider_call_leg_id: binding.provider_call_leg_id
        )

      with peer when is_binary(peer) <- get_in(leg.recovery, ["transfer_requested", "command_id"]),
           {:ok, owner} <- Vxpipe.Gateway.Telephony.LegSupervisor.lookup_outgoing(peer) do
        Enum.any?(Registry.keys(Vxpipe.Gateway.Telephony.LegRegistry, owner), fn
          {:scoped_telnyx, app, leg_id} ->
            app == binding.provider_connection_id and leg_id != binding.provider_call_leg_id

          _ ->
            false
        end)
      else
        _pending -> false
      end
    end)

    IO.puts("The linked destination is dialing. Hang up the caller handset now.")

    await("carrier confirms caller abandonment during the linked dial", 20_000, fn ->
      handset_leg_evidence(incoming, "transfer_abandoned")
    end)
  end

  defp disconnect_live_scribe(connection) do
    capability = connection.speech_to_text.capability
    original = :sys.get_state(capability).session
    input = :sys.get_state(CallEngine.Speech.Session.provider(original))
    recognizer = CallEngine.Speech.Session.provider(input.inner)
    assert :ok = GenServer.stop(:sys.get_state(recognizer).wire, :normal)
  end

  defp verify_handset_repeat(fixture, call, binding) do
    [{room, _}] = Registry.lookup(CallEngine.RoomRegistry, {fixture.tenant.key, call.room_id})
    id = binding.client_state_leg_id
    assert {:ok, facts} = Calls.fetch_call_facts(fixture.principal, call.id, fixture.options)
    caller = call.plan.participants["human"].participant_id
    agent = call.plan.participants["assistant"].participant_id

    known =
      for fact <- facts,
          fact.kind == :participant_transcription_final and fact.participant_id == caller,
          into: MapSet.new(),
          do: fact.correlation_id

    IO.puts("Transfer-test phrase recognized. Waiting for the caller to interrupt.")

    connection =
      await("caller starts the next question", 20_000, fn ->
        connection = Map.fetch!(:sys.get_state(room).connections, id)
        turn = connection.speech_to_text.turn
        if turn && not MapSet.member?(known, turn.id), do: connection
      end)

    lost_turn = connection.speech_to_text.turn.id
    disconnect_live_scribe(connection)

    await("caller confirms hearing the answer before transfer", 35_000, fn ->
      remote_phrase?(fixture, call, "transfer now")
    end)

    assert {:ok, facts} = Calls.fetch_call_facts(fixture.principal, call.id, fixture.options)

    assert Enum.any?(
             facts,
             &(&1.kind == :caller_speech_recovery and &1.connection_id == id and
                 &1.correlation_id == lost_turn and &1.payload["phase"] == "repeat_completed")
           )

    assert repeat_answer_count(facts, caller, agent) == 1
  end

  defp repeat_answer_count(facts, caller, agent) do
    questions =
      for fact <- facts,
          fact.kind == :participant_transcription_final and fact.participant_id == caller,
          is_binary(fact.correlation_id),
          String.contains?(String.downcase(fact.payload["text"]), "commercial properties"),
          into: MapSet.new(),
          do: fact.correlation_id

    Enum.count(facts, fn fact ->
      fact.kind == :agent_turn_completed and fact.participant_id == agent and
        fact.payload["outcome"] == "completed" and MapSet.member?(questions, fact.correlation_id)
    end)
  end

  defp transfer_settled?(incoming, binding, outcome) do
    alias Vxpipe.Persistence.Schema.{Call, TelephonyLeg, UsageObservation}

    call = Repo.get_by!(Call, public_id: incoming.id)

    leg =
      Repo.get_by!(TelephonyLeg,
        call_id: call.id,
        provider_call_leg_id: binding.provider_call_leg_id
      )

    peer = get_in(leg.recovery, ["transfer_requested", "command_id"])

    if call.state == :ended and call.gateway_cleanup_required and
         match?(%DateTime{}, call.gateway_cleanup_completed_at) and leg.state == "ended" and
         is_binary(peer) do
      observations = Repo.all_by(UsageObservation, call_id: call.id, capability: :telephony)
      transfer_usage_complete?(observations, binding, peer, outcome)
    else
      false
    end
  end

  defp transfer_usage_complete?(observations, binding, peer, outcome) do
    caller = binding.client_state_leg_id
    session = binding.provider_call_session_id
    original_leg = binding.provider_call_leg_id
    expected = if outcome == :answered, do: :succeeded, else: :failed

    terminals =
      observations
      |> Enum.reject(&(&1.outcome == :in_progress))
      |> Enum.group_by(& &1.attempt_id)

    case terminals do
      %{
        ^caller => [
          %{
            outcome: :succeeded,
            delivery_id: first,
            provider: %{"operation_id" => ^original_leg, "session_id" => ^session}
          }
        ],
        ^peer => [
          %{
            outcome: ^expected,
            delivery_id: second,
            provider: %{"operation_id" => linked_leg, "session_id" => ^session}
          }
        ]
      } ->
        is_binary(first) and is_binary(second) and first != second and
          is_binary(linked_leg) and linked_leg != original_leg

      _ ->
        false
    end
  end

  defp handset_leg_evidence(call, phase) do
    row = Repo.get_by!(Vxpipe.Persistence.Schema.Call, public_id: call.id)

    Vxpipe.Persistence.Schema.TelephonyLeg
    |> Repo.all_by(call_id: row.id)
    |> Enum.any?(fn leg -> Map.has_key?(leg.recovery || %{}, phase) end)
  end

  # Shared carrier acceptance. GPT-Live remains the talk-over receiver because its
  # provider-owned overlap lets it interject while the counter is still speaking.
  @long_session_minutes String.to_integer(
                          System.get_env("VXPIPE_LIVE_LONG_SESSION_MINUTES", "10")
                        )
  for {provider, label, key, phone_tag, round_trip_tag, barge_tag, long_tag} <- [
        {"openai", "GPT-Live", "OPENAI_API_KEY", :live_telephony_sts_openai,
         :live_telephony_sts_openai_round_trip, :live_telephony_sts_openai_barge_in,
         :live_telephony_long_openai_gpt_live},
        {"google", "Gemini Live", "GEMINI_API_KEY", :live_telephony_sts_gemini,
         :live_telephony_sts_gemini_round_trip, :live_telephony_sts_gemini_barge_in,
         :live_telephony_long_google_gemini_live}
      ] do
    @sts_provider provider
    @sts_label label
    @sts_key key
    # One speech-to-speech provider over one carrier pair: GPT-Live answers on a real phone
    # leg, so carrier audio formats, line audio and opening timing meet a real STS model.
    @tag :live_providers
    @tag :live_telephony
    @tag :live_telephony_sts
    @tag phone_tag
    @tag round_trip_tag
    @tag timeout: 120_000
    test "#{label} handles a real carrier call in both directions of audio", context do
      System.fetch_env!(@sts_key)

      fixture = live_fixture(context)

      pair =
        ConfiguredTelephonyFixture.publish_sts(
          fixture,
          "telnyx",
          "telnyx-b",
          :round_trip,
          @sts_provider
        )

      try do
        outgoing = submit(fixture, pair.outgoing, pair.to)

        incoming =
          await("incoming room", 20_000, fn ->
            assert {:ok, page} = Calls.list_calls(fixture.principal, fixture.options)
            Enum.find(page.calls, &(&1.flow_id == pair.incoming.flow_id))
          end)

        assert {:ok, incoming} =
                 Calls.fetch_call(fixture.tenant.key, incoming.id, fixture.options)

        try do
          await("#{@sts_label} opening heard on the phone", 25_000, fn ->
            remote_phrase?(fixture, incoming, "alpha")
          end)

          await(
            "the callee heard by #{@sts_label} and its reply heard on the phone",
            30_000,
            fn ->
              remote_phrase?(fixture, outgoing, "bravo") and
                remote_phrase?(fixture, incoming, "charlie")
            end
          )
        rescue
          error in ExUnit.AssertionError ->
            diagnose_media(fixture, outgoing, "outgoing #{@sts_label}")
            diagnose_media(fixture, incoming, "incoming")
            reraise error, __STACKTRACE__
        end

        first_monitor = monitor_call(fixture, outgoing)
        second_monitor = monitor_call(fixture, incoming)
        stop_room(fixture.tenant.key, outgoing.room_id)
        assert_receive {:DOWN, ^first_monitor, :process, _room, _reason}, 5_000
        assert_receive {:DOWN, ^second_monitor, :process, _room, _reason}, 10_000

        await("durable closure of both calls", 10_000, fn ->
          ended?(fixture, outgoing.id) and ended?(fixture, incoming.id)
        end)

        assert {:ok, final} = Calls.fetch_call(fixture.tenant.key, outgoing.id, fixture.options)
        assert final.outgoing_outcome == :answered

        IO.puts(
          "Live #{@sts_label} telnyx -> telnyx-b: opening heard on the phone; callee heard by the model; model reply heard on the phone; both rooms ended"
        )
      after
        cleanup(fixture.tenant.key)
      end
    end

    # A caller speaking over a GPT-Live reply on a real phone leg: the model must yield
    # and answer the interruption instead of finishing. The receiving GPT-Live can speak
    # during the count. Google yields through a room interruption; OpenAI owns its overlap.
    @tag :live_providers
    @tag :live_telephony
    @tag :live_telephony_sts
    @tag phone_tag
    @tag :live_telephony_sts_barge_in
    @tag barge_tag
    @tag timeout: 150_000
    test "#{label} yields when the phone caller speaks over its reply", context do
      System.fetch_env!(@sts_key)

      fixture = live_fixture(context)

      pair =
        ConfiguredTelephonyFixture.publish_sts(
          fixture,
          "telnyx",
          "telnyx-b",
          :barge_in,
          @sts_provider
        )

      try do
        outgoing = submit(fixture, pair.outgoing, pair.to)

        incoming =
          await("incoming room", 20_000, fn ->
            assert {:ok, page} = Calls.list_calls(fixture.principal, fixture.options)
            Enum.find(page.calls, &(&1.flow_id == pair.incoming.flow_id))
          end)

        assert {:ok, incoming} =
                 Calls.fetch_call(fixture.tenant.key, incoming.id, fixture.options)

        try do
          await("the model starts counting after Ready", 40_000, fn ->
            remote_phrase?(fixture, outgoing, "ready") and
              Enum.any?(~w(one two three), &remote_phrase?(fixture, incoming, &1))
          end)

          # Gemini yields through a room interruption; GPT-Live owns its overlap.
          await("the model yields to the caller and says it stopped", 45_000, fn ->
            barge_in_observed?(fixture, outgoing, incoming, @sts_provider) and
              remote_phrase?(fixture, incoming, "stopped")
          end)

          refute remote_phrase?(fixture, incoming, "thirty"),
                 "the model finished counting despite being spoken over"
        rescue
          error in ExUnit.AssertionError ->
            print_heard(fixture, outgoing, "#{@sts_label} room heard")
            print_heard(fixture, incoming, "phone side heard")
            diagnose_media(fixture, outgoing, "outgoing #{@sts_label}")
            diagnose_media(fixture, incoming, "incoming GPT-Live receiver")
            reraise error, __STACKTRACE__
        end

        IO.puts(
          "Live #{@sts_label} barge-in telnyx -> telnyx-b: model counted, the parties overlapped, and the model stopped short of thirty"
        )
      after
        cleanup(fixture.tenant.key)
      end
    end

    # Long session, billed: never selected by `live_providers`, `live_telephony` or a provider
    # tag. Select the provider's explicit long tag. The selected STS agent trades Ping/Pong
    # with a text agent for VXPIPE_LIVE_LONG_SESSION_MINUTES (default 10), exercising session
    # limits and renewal while requiring recent remote speech and both live rooms.
    @tag :live_long
    @tag long_tag
    @tag timeout: @long_session_minutes * 60_000 + 300_000
    test "a #{label} phone call stays live for the whole long session", context do
      System.fetch_env!(@sts_key)

      duration_ms = @long_session_minutes * 60_000
      fixture = live_fixture(context)

      pair =
        ConfiguredTelephonyFixture.publish_sts(
          fixture,
          "telnyx",
          "telnyx-b",
          {:long_session, duration_ms},
          @sts_provider
        )

      try do
        outgoing = submit(fixture, pair.outgoing, pair.to)

        incoming =
          await("incoming room", 20_000, fn ->
            assert {:ok, page} = Calls.list_calls(fixture.principal, fixture.options)
            Enum.find(page.calls, &(&1.flow_id == pair.incoming.flow_id))
          end)

        assert {:ok, incoming} =
                 Calls.fetch_call(fixture.tenant.key, incoming.id, fixture.options)

        started = System.monotonic_time(:millisecond)

        try do
          await("the first Ping/Pong exchange", 45_000, fn ->
            remote_phrase?(fixture, incoming, "ping") and
              remote_phrase?(fixture, outgoing, "pong")
          end)

          watch_started = System.monotonic_time(:millisecond)
          watch_long_session(fixture, outgoing, incoming, watch_started, duration_ms)
        rescue
          error in ExUnit.AssertionError ->
            elapsed = div(System.monotonic_time(:millisecond) - started, 1_000)
            IO.puts("Live #{@sts_label} long session stopped after #{elapsed} s")
            print_session_end(fixture, outgoing, "#{@sts_label} room")
            print_session_end(fixture, incoming, "phone side")
            diagnose_media(fixture, outgoing, "long outgoing #{@sts_label}")
            diagnose_media(fixture, incoming, "long phone receiver")
            reraise error, __STACKTRACE__
        end

        IO.puts(
          "Live #{@sts_label} long session telnyx -> telnyx-b: #{@long_session_minutes} min, " <>
            "#{count_phrase(fixture, incoming, "ping")} pings heard on the phone, call still live"
        )
      after
        cleanup(fixture.tenant.key)
      end
    end
  end

  @tag :live_providers
  @tag :live_telephony
  @tag :live_telephony_unanswered
  @tag timeout: 90_000
  test "an unrouteable dial ends within its five-second ring bound", context do
    fixture = live_fixture(context)

    pair =
      ConfiguredTelephonyFixture.publish(fixture, "telnyx", "telnyx-b",
        answered?: false,
        ring_timeout_ms: 5_000
      )

    try do
      outgoing = submit(fixture, pair.outgoing, pair.to)

      final =
        await("bounded non-answer outcome", 10_000, fn ->
          assert {:ok, call} = Calls.fetch_call(fixture.tenant.key, outgoing.id, fixture.options)
          if call.state in [:ended, :failed], do: call
        end)

      assert final.outgoing_outcome in [:no_answer, :busy, :rejected, :failed, :unknown]
      assert is_nil(final.answered_at)
      assert %DateTime{} = final.dial_submitted_at
      assert %DateTime{} = final.dial_ended_at
      assert DateTime.diff(final.dial_ended_at, final.dial_submitted_at, :millisecond) <= 8_000
      assert {:ok, page} = Calls.list_calls(fixture.principal, fixture.options)
      assert length(page.calls) == 1

      IO.puts(
        "Live unanswered Telnyx -> Telnyx: no published receiving route; one call; bounded outcome #{final.outgoing_outcome}; no answer timestamp"
      )
    after
      cleanup(fixture.tenant.key)
    end
  end

  @tag :live_providers
  @tag :live_twilio
  @tag :live_telephony_transfer
  @tag timeout: 120_000
  test "Twilio privately transfers with real destination press-1 and selective hangup", context do
    require_twilio!()
    once = start_supervised!({Agent, fn -> false end})
    observer = self()

    destination_gate =
      start_supervised!(
        {Agent, fn -> %{open?: false, waiting: [], observer: observer} end},
        id: :destination_gate
      )

    start_supervised!({Registry, keys: :unique, name: LiveTelephonyPeerSocket.Registry})
    fixture = live_fixture(context, LiveTelephonyPeerSocket)
    configured = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    Application.put_env(
      :vxpipe_call_engine,
      Vxpipe.CallEngine.Application,
      Keyword.update!(
        configured,
        :agent_runtime,
        &Keyword.put(
          &1,
          :fixture,
          {LiveTelephonyTransferModel, once: once, destination_gate: destination_gate}
        )
      )
    )

    publications = ConfiguredTelephonyFixture.publish_transfer(fixture)

    try do
      caller = submit(fixture, publications.caller)
      reception = await_incoming_call(fixture, publications.reception)
      destination = await_incoming_call(fixture, publications.destination)
      destination_binding = await_peer_binding(fixture, destination, "human")
      support_binding = await_peer_binding(fixture, reception, "support")

      await("remote private briefing", 15_000, fn ->
        remote_phrase?(fixture, destination, "delta") or
          remote_phrase?(fixture, destination, "check")
      end)

      await("destination-only press-1 readiness", 15_000, fn ->
        match?(
          {:ok,
           %{transfer_acceptance_ready?: true, attachment: %{admission: :transfer_preparation}}},
          MediaSupervisor.snapshot(support_binding.client_state_leg_id)
        )
      end)

      refute remote_phrase?(fixture, caller, "delta")
      refute remote_phrase?(fixture, caller, "check")
      refute remote_phrase?(fixture, caller, "bravo")
      refute remote_phrase?(fixture, destination, "alpha")

      assert {:ok, destination} =
               Calls.fetch_call(fixture.tenant.key, destination.id, fixture.options)

      assert {:ok, peer} = LiveTelephonyPeer.new(fixture, destination, destination_binding)
      assert :ok = LiveTelephonyPeer.press_one(peer)

      assert_receive {:live_socket_result,
                      %{
                        provider: :twilio,
                        event: :dtmf,
                        result: :ok,
                        dtmf_track: track,
                        dtmf_press_one?: true
                      }},
                     5_000

      IO.puts("Real Twilio destination press-1 track: #{track}")

      await("accepted human bridge", 10_000, fn ->
        match?(
          {:ok, %{attachment: %{admission: :main}}},
          MediaSupervisor.snapshot(support_binding.client_state_leg_id)
        )
      end)

      assert :ok = LiveTelephonyTransferModel.open_destination(destination_gate)

      await("reciprocal speech across the human bridge", 20_000, fn ->
        remote_phrase?(fixture, caller, "bravo") and remote_phrase?(fixture, destination, "alpha")
      end)

      refute remote_phrase?(fixture, caller, "delta")
      refute remote_phrase?(fixture, caller, "check")
      assert_transfer_completed(fixture, reception)
      assert {:ok, page} = Calls.list_calls(fixture.principal, fixture.options)
      assert length(page.calls) == 3

      caller_monitor = monitor_call(fixture, caller)
      reception_monitor = monitor_call(fixture, reception)
      destination_monitor = monitor_call(fixture, destination)
      support_monitor = Process.monitor(support_binding.leg)
      assert {:ok, media} = MediaSupervisor.snapshot(support_binding.client_state_leg_id)
      media_monitor = Process.monitor(media.connection)

      assert :ok = LiveTelephonyPeer.hangup(peer)
      assert_receive {:DOWN, ^destination_monitor, :process, _, _}, 10_000
      assert_receive {:DOWN, ^support_monitor, :process, _, _}, 10_000
      assert_receive {:DOWN, ^media_monitor, :process, _, _}, 5_000
      caller_binding = await_peer_binding(fixture, reception, "human")

      assert {:ok, %{attachment: %{admission: :main}}} =
               MediaSupervisor.snapshot(caller_binding.client_state_leg_id)

      refute_receive {:DOWN, ^caller_monitor, :process, _, _}, 100
      refute_receive {:DOWN, ^reception_monitor, :process, _, _}, 100

      stop_room(fixture.tenant.key, reception.room_id)
      assert_receive {:DOWN, ^reception_monitor, :process, _, _}, 5_000
      assert_receive {:DOWN, ^caller_monitor, :process, _, _}, 10_000

      await("all three durable call/archive closures", 10_000, fn ->
        Enum.all?([caller, reception, destination], &ended?(fixture, &1.id))
      end)

      IO.puts(
        "Live Twilio transfer: remote private briefing; real destination press-1; reciprocal bridge speech; selective destination hangup; three archives closed"
      )
    rescue
      error in ExUnit.AssertionError ->
        assert {:ok, page} = Calls.list_calls(fixture.principal, fixture.options)

        Enum.each(page.calls, fn summary ->
          assert {:ok, call} = Calls.fetch_call(fixture.tenant.key, summary.id, fixture.options)
          diagnose_media(fixture, call, "transfer")
        end)

        reraise error, __STACKTRACE__
    after
      cleanup(fixture.tenant.key)
    end
  end

  defp await_incoming_call(fixture, publication) do
    incoming =
      await("published incoming transfer room", 20_000, fn ->
        assert {:ok, page} = Calls.list_calls(fixture.principal, fixture.options)
        Enum.find(page.calls, &(&1.flow_id == publication.flow_id))
      end)

    assert {:ok, call} = Calls.fetch_call(fixture.tenant.key, incoming.id, fixture.options)
    call
  end

  defp await_peer_binding(fixture, call, key) do
    participant = Map.fetch!(call.plan.participants, key)

    await("correlated carrier media binding", 5_000, fn ->
      case LiveTelephonyPeerSocket.binding(
             fixture.tenant.key,
             call.id,
             participant.participant_id
           ) do
        {:ok, binding} -> binding
        {:error, :peer_not_connected} -> nil
      end
    end)
  end

  defp assert_transfer_completed(fixture, call) do
    assert {:ok, facts} = Calls.fetch_call_facts(fixture.principal, call.id, fixture.options)

    started =
      Enum.filter(facts, &(&1.kind == :tool_call_started and &1.payload["name"] == "transfer"))

    assert length(started) == 1

    assert Enum.any?(
             facts,
             &(&1.kind == :tool_call_completed and
                 &1.payload["name"] == "transfer" and
                 &1.payload["result"]["status"] == "completed")
           )
  end

  test "the transfer gate requires independent carrier terminal evidence for both attempts" do
    caller = %{
      attempt_id: "caller",
      provider: %{"operation_id" => "original-leg", "session_id" => "session"},
      outcome: :succeeded,
      delivery_id: "caller-hangup"
    }

    peer = %{
      caller
      | attempt_id: "peer",
        provider: %{"operation_id" => "linked-leg", "session_id" => "session"},
        delivery_id: "peer-hangup"
    }

    binding = %{
      client_state_leg_id: "caller",
      provider_call_leg_id: "original-leg",
      provider_call_session_id: "session"
    }

    check = &transfer_usage_complete?(&1, binding, "peer", &2)
    assert check.([caller, peer], :answered)
    assert check.([caller, %{peer | outcome: :failed}], :unanswered)
    refute check.([caller], :answered)
    refute check.([caller, peer, peer], :answered)
    refute check.([caller, peer], :unanswered)
    refute check.([caller, %{peer | provider: caller.provider}], :answered)
    refute check.([caller, %{peer | delivery_id: caller.delivery_id}], :answered)

    refute check.(
             [caller, %{peer | provider: %{peer.provider | "session_id" => "other"}}],
             :answered
           )
  end

  test "the handset repeat check counts only answers to the repeated question" do
    final = %{
      kind: :participant_transcription_final,
      participant_id: "caller",
      correlation_id: "question",
      payload: %{"text" => "Do you service commercial properties?"}
    }

    reply = %{
      kind: :agent_turn_completed,
      participant_id: "agent",
      correlation_id: "question",
      payload: %{"outcome" => "completed"}
    }

    earlier = %{reply | correlation_id: "opt-in"}
    assert repeat_answer_count([final, earlier], "caller", "agent") == 0
    assert repeat_answer_count([final, earlier, reply], "caller", "agent") == 1
    assert repeat_answer_count([final, reply, reply], "caller", "agent") == 2
  end

  test "handset transfer fixture keeps its caller, outbound identity and peer within the test pool",
       context do
    settings = synthetic_settings()
    fixture = ConfiguredTelephonyFixture.new_handset(context.options, settings)
    reception = ConfiguredTelephonyFixture.publish_handset_recovery(fixture, "synthetic-scribe")
    destination = ConfiguredTelephonyFixture.publish_handset_destination(fixture)

    for publication <- [reception, destination] do
      refute Map.has_key?(publication.flow_definition, "wait_sounds")
    end

    assert reception.flow_definition["transfer_policy"]["recovery_destination"] == "support"

    assert reception.flow_definition["participants"]["human"]["connection"]["number"] ==
             settings.numbers["telnyx-b"]

    assert reception.flow_definition["participants"]["support"]["connection"]["number"] ==
             settings.numbers["telnyx"]

    assert destination.flow_definition["participants"]["human"]["connection"]["number"] ==
             settings.numbers["telnyx"]
  end

  test "automated recovery uses two machine numbers and a distinct transfer destination",
       context do
    settings = synthetic_settings()
    numbers = settings.numbers
    fixture = ConfiguredTelephonyFixture.new(context.options, %{settings | numbers: numbers})
    pair = ConfiguredTelephonyFixture.publish_automated_recovery(fixture, "synthetic-scribe")

    for publication <- [pair.outgoing, pair.destination] do
      assistant = publication.flow_definition["participants"]["assistant"]
      assert assistant["first_message"] == %{"mode" => "wait_for_input"}
      assert assistant["prompt"] =~ "Stay silent and transcribe only."
    end

    assert pair.to == numbers["telnyx"]

    assert pair.incoming.flow_definition["participants"]["human"]["connection"]["number"] ==
             pair.to

    assert pair.incoming.flow_definition["participants"]["support"]["connection"]["number"] ==
             numbers["telnyx-b"]

    assert pair.destination.flow_definition["participants"]["human"]["connection"]["number"] ==
             numbers["telnyx-b"]
  end

  test "handset recovery gives the caller a spoken cue with time to interrupt", context do
    fixture = ConfiguredTelephonyFixture.new_handset(context.options, synthetic_settings())
    reception = ConfiguredTelephonyFixture.publish_handset_recovery(fixture, "synthetic-scribe")
    prompt = reception.flow_definition["participants"]["assistant"]["prompt"]

    assert prompt =~
             "When the caller says transfer test, read the following acknowledgment in full:"

    assert prompt =~
             "I heard you say transfer test. You can interrupt me now. I will keep speaking for a few more seconds so that you have time to ask your next question. If you are still listening, this is the end of that acknowledgment."
  end

  test "encrypted carrier bindings publish opposing routes without dialing", context do
    fixture = ConfiguredTelephonyFixture.new(context.options, synthetic_settings())

    assert {:ok, telnyx} =
             TelephonyServices.resolve(fixture.tenant.key, "live-telnyx", fixture.options)

    assert telnyx.service.credential_owner == :platform
    assert telnyx.service.answering_machine_detection == :disabled

    assert {:ok, twilio} =
             TelephonyServices.resolve(fixture.tenant.key, "live-twilio", fixture.options)

    assert twilio.service.ingress_key == "vxp-test-twilio"
    assert twilio.service.answering_machine_detection == :disabled

    for {dialing, receiving} <- [{"twilio", "telnyx"}, {"telnyx", "twilio"}] do
      pair = ConfiguredTelephonyFixture.publish(fixture, dialing, receiving)
      assert pair.outgoing.flow_definition["outgoing_call"]["ring_timeout_ms"] == 15_000
      assert pair.incoming.flow_definition["incoming_call"]["caller"] == "human"

      assert {:ok, call} =
               Calls.claim_outgoing_call(
                 fixture.principal,
                 pair.outgoing.flow_id,
                 %{},
                 pair.to,
                 nil,
                 fixture.options
               )

      assert call.plan.direction == :outgoing
      human = Map.fetch!(call.plan.participants, call.plan.entry_caller)
      assert human.telephony_service.provider == dialing
      assert human.connection.number == Map.fetch!(fixture.settings.numbers, receiving)
      serialized = :erlang.term_to_binary(pair)
      refute String.contains?(serialized, "synthetic-private")
      assert call.state == :admitting
    end
  end

  test "assembled production endpoint keeps outgoing authentication before dialing", context do
    fixture = ConfiguredTelephonyFixture.new(context.options, synthetic_settings())
    pair = ConfiguredTelephonyFixture.publish(fixture, "twilio", "telnyx")

    endpoint =
      Vxpipe.Gateway.HTTP.Endpoint.init(ConfiguredTelephonyFixture.endpoint_options(fixture))

    health = Plug.Test.conn(:get, "/healthz") |> Vxpipe.Gateway.HTTP.Endpoint.call(endpoint)
    assert health.status == 200

    url =
      "/api/tenants/#{fixture.tenant.key}/flows/#{pair.outgoing.flow_id}/calls"

    response =
      Plug.Test.conn(:post, url, "{}")
      |> Plug.Conn.put_req_header("content-type", "application/json")
      |> Vxpipe.Gateway.HTTP.Endpoint.call(endpoint)

    assert response.status == 401
    assert {:ok, page} = Calls.list_calls(fixture.principal, fixture.options)
    assert page.calls == []
  end

  test "published speech starts through encrypted resolution after the dialed callee connects",
       context do
    fixture = ConfiguredTelephonyFixture.new(context.options, synthetic_settings())
    pair = ConfiguredTelephonyFixture.publish(fixture, "twilio", "telnyx")

    assert {:ok, call} =
             Calls.claim_outgoing_call(
               fixture.principal,
               pair.outgoing.flow_id,
               %{},
               pair.to,
               nil,
               fixture.options
             )

    original = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    on_exit(fn ->
      Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, original)
    end)

    on_exit(fn -> cleanup(fixture.tenant.key) end)

    configured = synthetic_engine_settings(original)

    Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, configured)

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call_raw(call.plan,
               credential_source: {Vxpipe.Calls.ProviderCredentialSource, fixture.options},
               outbound_leg_connector:
                 {Vxpipe.CallEngine.TestOutboundLegConnector,
                  %{observer: self(), owner: self(), block?: true}}
             )

    assert_receive {:test_outbound_leg_connect, worker, _request, _timeout}, 1_000
    refute_received {:test_tts_transport_started, _, _}
    refute_received {:test_tts_control, _, _}
    refute_received {:vxpipe_outgoing_submission, _token, _result}
    send(worker, :release_test_dial)
    sink = start_supervised!({CallEngine.TestAudioOutputSink, observer: self()})
    track = %{track_id: "callee", codec: :linear16, sample_rate: 16_000, channels: 1}

    assert {:ok, _} =
             CallEngine.TestCallStartup.attach_caller(call.plan, room, sink, input_track: track)

    assert_receive {:test_tts_transport_started, _wire, connection}, 5_000
    assert connection.url =~ "api.deepgram.com/v2/speak"
    query = connection.url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    assert query["sample_rate"] == "48000"
    CallEngine.TestCallStartup.await_ready(room.room_id)

    assert {:ok, monitor} =
             CallEngine.monitor_room(fixture.tenant.key, call.room_id, room.incarnation_id)

    cleanup(fixture.tenant.key)
    assert_receive {:DOWN, ^monitor, :process, _room, _reason}, 5_000
  end

  test "production outgoing connector submits once through an encrypted carrier binding",
       context do
    settings = %{
      synthetic_settings()
      | auth_token: "observer:" <> List.to_string(:erlang.pid_to_list(self()))
    }

    fixture = ConfiguredTelephonyFixture.new(context.options, settings)
    pair = ConfiguredTelephonyFixture.publish(fixture, "twilio", "telnyx")
    original = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    on_exit(fn ->
      Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, original)
    end)

    on_exit(fn -> cleanup(fixture.tenant.key) end)

    configured =
      ConfiguredTelephonyFixture.engine_settings(original,
        wire_module: Vxpipe.CallEngine.TestTextToSpeechTransport,
        wire_options: [observer: self(), ready_on_start: true]
      )

    Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, configured)

    endpoint =
      Endpoint.init(
        ConfiguredTelephonyFixture.endpoint_options(
          fixture,
          %{twilio: Vxpipe.Gateway.TestTwilioTelephonyAdapter}
        )
      )

    path =
      "/api/tenants/#{fixture.tenant.key}/flows/#{pair.outgoing.flow_id}/calls"

    response =
      Plug.Test.conn(:post, path, JSON.encode!(%{"to" => pair.to}))
      |> Plug.Conn.put_req_header("content-type", "application/json")
      |> Plug.Conn.put_req_header("authorization", "Bearer " <> fixture.key.secret)
      |> Endpoint.call(endpoint)

    assert response.status == 201
    assert_receive {:test_twilio_dial, request}, 1_000
    assert request.to == fixture.settings.numbers["telnyx"]
    assert request.from == fixture.settings.numbers["twilio"]
    assert request.answering_machine_detection == :disabled
    refute_received {:test_twilio_dial, _duplicate}
    cleanup(fixture.tenant.key)
    assert_receive {:test_twilio_end_leg, _ended}, 5_000
  end

  @tag :integration
  test "a SIPp call reaches the published tenant flow through the saved SIP trunk", context do
    alias Vxpipe.Gateway.Telephony.SIP.Trunk
    alias Vxpipe.Gateway.TestSIPCaller

    fixture = sip_fixture(context)
    publication = ConfiguredTelephonyFixture.publish_sip(fixture)
    tenant = fixture.tenant.key
    [peer, local] = TestSIPCaller.ports(2)

    config = %{
      "tenant" => tenant,
      "service" => "saved-sip",
      "trunk" => "qa-trunk",
      "domain" => "127.0.0.1",
      "bind" => ["127.0.0.1", local],
      "peers" => [["127.0.0.1", peer]],
      "numbers" => ["+15550001000"],
      "media_ip" => "127.0.0.1",
      "media_ports" => [28200, 28219],
      "remote_media_ips" => ["127.0.0.1"],
      "remote_media_ports" => [1024, 65535]
    }

    spec = sip_spec(fixture, config)
    trunk = start_supervised!(spec)
    assert Trunk.port(trunk) == local

    client = TestSIPCaller.dial(peer, local)
    assert_receive {:test_stt_transport_started, _, _}, 6000
    call = await_incoming_call(fixture, publication)
    human = Map.fetch!(call.plan.participants, call.plan.entry_caller)
    assert human.connection.connection_type == "sip"
    assert human.telephony_service.connection_type == "sip"
    assert call.tenant_key == tenant
    assert call.gateway_cleanup_required
    assert :ok = CallEngine.TestCallStartup.await_open(call.plan)
    monitor = monitor_call(fixture, call)
    assert :ok = CallEngine.hangup_call(tenant, call.room_id, call.incarnation_id)
    assert_receive {:DOWN, ^monitor, :process, _, _}, 5000
    assert {_, 0} = Task.await(client, 12000)

    assert_sip_completed(fixture, call)
    assert_media_released(config)
  end

  @tag :live_sip_mixed
  @tag capture_log: [level: :warning]
  @tag timeout: 120_000
  test "a saved SIP caller reaches a different tenant on Telnyx Call Control", context do
    alias Vxpipe.Gateway.{TestSIPCall, TestSIPCarrier}
    start_supervised!({Registry, keys: :unique, name: LiveTelephonyPeerSocket.Registry})
    receiver = websocket_receiver(context)
    publication = ConfiguredTelephonyFixture.publish_telnyx_receiver(receiver)
    caller = ConfiguredTelephonyFixture.new_sip_caller(context.options)
    tenant = caller.tenant.key
    on_exit(fn -> cleanup(tenant) end)
    refute tenant == receiver.tenant.key

    TestSIPCarrier.with_published_call(tenant, "saved-sip", fn setup ->
      # The runner always assigns the second number to SIP. Reverse the
      # dial direction to leave the first number on the webhook application.
      carrier = %{
        setup
        | origin: setup.destination,
          destination: setup.origin,
          config: Map.put(setup.config, "numbers", [])
      }

      ConfiguredTelephonyFixture.configure_sip(caller, carrier)
      dial_published_sip(caller, carrier)
      call = await_incoming_call(receiver, publication)
      binding = await_peer_binding(receiver, call, call.plan.entry_caller)
      assert binding.tenant_id == receiver.tenant.key
      assert is_nil(binding.connection_type)
      assert is_binary(binding.provider_call_control_id)

      await("WebSocket media attached to the receiving room", 5_000, fn ->
        match?(
          {:ok, %{attachment: %{admission: :main}}},
          MediaSupervisor.snapshot(binding.client_state_leg_id)
        )
      end)

      monitor = monitor_call(receiver, call)

      assert :ok = TestSIPCall.hangup(carrier.guard, "qa-out")
      assert_receive {:sip_event, %{leg_id: "qa-out", kind: :ended, end_reason: :hangup}}, 5_000
      assert_receive {:DOWN, ^monitor, :process, _, _}, 10_000

      await("Call Control cleanup", 10_000, fn ->
        {:ok, stored} = Calls.fetch_call(receiver.tenant.key, call.id, receiver.options)
        stored.state == :ended and not is_nil(stored.gateway_cleanup_completed_at)
      end)

      assert {:ok, %{calls: []}} = Calls.list_calls(caller.principal, caller.options)
      assert {:ok, page} = Calls.list_calls(receiver.principal, receiver.options)
      assert Enum.map(page.calls, & &1.id) == [call.id]
      assert_media_released(carrier.config)
    end)
  end

  defp websocket_receiver(context) do
    settings = %{
      synthetic_settings()
      | public_url: System.fetch_env!("TELEPHONY_TEST_PUBLIC_URL"),
        application_id: System.fetch_env!("TELNYX_APP_ID"),
        telnyx_key: System.fetch_env!("TELNYX_API_KEY"),
        public_key: System.fetch_env!("TELNYX_PUBLIC_KEY"),
        account_sid: nil,
        auth_token: nil,
        numbers: %{"telnyx" => System.fetch_env!("TELNYX_TEST_FROM")}
    }

    track_live_calls(context, settings)
    fixture = sip_fixture(context, true, settings)
    start_live_endpoint(fixture, LiveTelephonyPeerSocket, true)
  end

  @tag :live_sip_restart
  @tag capture_log: [level: :warning]
  @tag timeout: 60_000
  test "an active published SIP call ends once on supervised restart and releases media",
       context do
    exercise_published_sip(context, :restart)
  end

  @tag :live_sip_startup
  @tag capture_log: [level: :warning]
  @tag timeout: 60_000
  test "a Telnyx caller hangs up during published SIP room startup", context do
    exercise_published_sip(context, :startup)
  end

  defp exercise_published_sip(context, mode) do
    alias Vxpipe.Gateway.TestSIPCarrier

    fixture = sip_fixture(context, mode != :startup)
    tenant = fixture.tenant.key

    TestSIPCarrier.with_published_call(tenant, "saved-sip", fn carrier ->
      publication = ConfiguredTelephonyFixture.publish_sip(fixture, carrier)
      spec = dial_published_sip(fixture, carrier)
      assert_receive {:test_stt_transport_started, _, _}, 6_000
      call = await_incoming_call(fixture, publication)
      monitor = monitor_call(fixture, call)
      interrupt_sip_call(mode, call, spec, carrier.guard)
      assert_receive {:sip_event, %{leg_id: "qa-out", kind: :ended}}, 5_000
      assert_receive {:DOWN, ^monitor, :process, _, _}, 5_000
      if mode == :restart, do: start_registered_trunk(spec)
      assert_media_released(carrier.config)
      history = assert_sip_completed(fixture, call)
      assert_private_history(history, carrier.login)
    end)
  end

  defp dial_published_sip(fixture, carrier) do
    alias Vxpipe.Gateway.TestSIPCarrier
    alias Vxpipe.Gateway.Telephony.ConfiguredService
    {:ok, snapshot} = TelephonyServices.resolve(fixture.tenant.key, "saved-sip", fixture.options)
    {:ok, service} = ConfiguredService.from_snapshot(snapshot, nil)
    spec = sip_spec(fixture, carrier.config)
    start_registered_trunk(spec)
    :carrier = TestSIPCarrier.dial_room(carrier, service)
    assert_receive {:sip_event, %{leg_id: "qa-out", kind: :answered}}, 8_000
    spec
  end

  defp interrupt_sip_call(:restart, call, spec, _guard) do
    assert :ok = CallEngine.TestCallStartup.await_open(call.plan)
    # Preserve TLS for BYE while interrupting the active account.
    stop_supervised!(spec.id)
  end

  defp interrupt_sip_call(:startup, call, _spec, guard) do
    # Hold the recognition transport's ready signal. The call has answered
    # but caller audio is still gated when the real caller sends BYE.
    assert :opening_audio =
             CallEngine.RoomAuthority.input_admission(call.tenant_key, call.room_id)

    assert :ok = Vxpipe.Gateway.TestSIPCall.hangup(guard, "qa-out")
  end

  defp start_registered_trunk(spec) do
    pid = start_supervised!(spec)
    assert is_integer(Vxpipe.Gateway.Telephony.SIP.Trunk.port(pid))
  end

  defp sip_fixture(context, ready? \\ true, settings \\ synthetic_settings()) do
    fixture = ConfiguredTelephonyFixture.new(context.options, settings)
    tenant = fixture.tenant.key
    original = Application.fetch_env!(:vxpipe_call_engine, CallEngine.Application)

    on_exit(fn -> cleanup(tenant) end)

    configured = synthetic_engine_settings(original, ready?)
    runtime = Keyword.take(configured, [:speech_to_text, :text_to_speech])
    %{fixture | options: Keyword.put(fixture.options, :speech_runtime, runtime)}
  end

  defp sip_spec(fixture, config) do
    alias Vxpipe.Gateway.Telephony.SIP.Configuration

    http =
      Vxpipe.Gateway.Application.http_options(
        http: ConfiguredTelephonyFixture.endpoint_options(fixture),
        managed_cleanup: [enabled: true]
      )

    [spec] = Configuration.children([config], http)
    spec
  end

  defp assert_sip_completed(fixture, call) do
    alias Vxpipe.Persistence.Schema.{Call, TelephonyLeg, UsageObservation}

    await("SIP carrier cleanup completion", 5_000, fn ->
      stored = Repo.get_by!(Call, public_id: call.id)

      stored.state == :ended and stored.gateway_cleanup_required and
        not is_nil(stored.gateway_cleanup_completed_at)
    end)

    stored = Repo.get_by!(Call, public_id: call.id)
    assert [%{state: "ended"}] = Repo.all_by(TelephonyLeg, call_id: stored.id)
    usage = Repo.all_by(UsageObservation, call_id: stored.id, capability: :telephony)
    assert [_terminal] = Enum.reject(usage, &(&1.outcome == :in_progress))

    for %{measurement: measurement} when is_map(measurement) <- usage do
      assert measurement["provenance"] == "locally_measured"
      assert measurement["component"] in ["carrier_legs", "connection_duration"]
    end

    assert {:ok, page} = Calls.list_calls(fixture.principal, fixture.options)
    assert Enum.map(page.calls, & &1.id) == [call.id]
    assert {:ok, facts} = Calls.fetch_call_facts(fixture.principal, call.id, fixture.options)
    {page, facts, usage}
  end

  defp assert_private_history(history, login) do
    encoded = :erlang.term_to_binary(history)

    if :binary.match(encoded, [login.username, login.password]) != :nomatch,
      do: flunk("SIP login appeared in call history")
  end

  defp assert_media_released(config) do
    alias Vxpipe.Gateway.Telephony.SIP.{Configuration, Ports}
    options = Configuration.trunk!(config)

    for port <- options[:media_ports], rem(port, 2) == 0 do
      assert {:ok, pair} = Ports.reserve(options[:media_ip], port..(port + 1))
      Ports.close(pair)
    end
  end

  defp synthetic_engine_settings(original, stt_ready? \\ true) do
    original
    |> ConfiguredTelephonyFixture.engine_settings(
      wire_module: CallEngine.TestTextToSpeechTransport,
      wire_options: [observer: self(), ready_on_start: true]
    )
    |> update_in(
      [:speech_to_text, :providers, Vxpipe.Providers.Deepgram.STTSession],
      fn settings ->
        Keyword.merge(settings,
          wire_module: CallEngine.TestSpeechToTextTransport,
          wire_options: [observer: self(), ready_on_start: stt_ready?]
        )
      end
    )
  end

  @tag :integration
  test "signed incoming Twilio admission starts the published encrypted call", context do
    assert_signed_incoming(context, "https://telephony.example.test", 0, nil)
  end

  @tag :live_providers
  @tag :live_telephony
  @tag :live_telephony_endpoint
  test "public Funnel admits a signed synthetic Twilio call without carrier dialing", context do
    public_url = System.fetch_env!("TELEPHONY_TEST_PUBLIC_URL")
    port = System.fetch_env!("TELEPHONY_TEST_PORT") |> String.to_integer()
    endpoints = PublicTelephonyEndpoint.resolve(public_url)
    assert_signed_incoming(context, public_url, port, endpoints)
  end

  defp assert_signed_incoming(context, public_url, listener_port, request_origin) do
    settings = %{
      synthetic_settings()
      | auth_token: "observer:" <> List.to_string(:erlang.pid_to_list(self()))
    }

    settings = %{settings | public_url: public_url}
    fixture = ConfiguredTelephonyFixture.new(context.options, settings)
    pair = ConfiguredTelephonyFixture.publish(fixture, "telnyx", "twilio")
    original = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    on_exit(fn ->
      Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, original)
    end)

    on_exit(fn -> cleanup(fixture.tenant.key) end)

    Application.put_env(
      :vxpipe_call_engine,
      Vxpipe.CallEngine.Application,
      ConfiguredTelephonyFixture.engine_settings(original,
        wire_module: Vxpipe.CallEngine.TestTextToSpeechTransport,
        wire_options: [observer: self(), ready_on_start: true]
      )
    )

    endpoint_options =
      ConfiguredTelephonyFixture.endpoint_options(
        fixture,
        %{twilio: Vxpipe.Gateway.TestTwilioTelephonyAdapter}
      )

    server =
      start_supervised!(
        {Bandit,
         plug: {Endpoint, endpoint_options},
         ip: :loopback,
         port: listener_port,
         startup_log: false}
      )

    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    path = "/api/telephony/twilio/vxp-test-twilio/voice"

    parameters = %{
      "AccountSid" => settings.account_sid,
      "CallSid" => "CA00000000000000000000000000000002",
      "CallStatus" => "ringing",
      "Direction" => "inbound",
      "From" => settings.numbers["telnyx"],
      "To" => settings.numbers["twilio"]
    }

    signed =
      parameters
      |> Enum.sort()
      |> Enum.reduce(
        settings.public_url <> path,
        fn {key, value}, input -> input <> key <> value end
      )

    signature = :crypto.mac(:hmac, :sha, settings.auth_token, signed) |> Base.encode64()

    options = [
      headers: [
        {"content-type", "application/x-www-form-urlencoded"},
        {"x-twilio-signature", signature}
      ],
      body: URI.encode_query(parameters),
      retry: false
    ]

    result =
      if request_origin do
        endpoint = await_public_endpoint(request_origin)
        PublicTelephonyEndpoint.request(endpoint, :post, path, options)
      else
        Req.post("http://127.0.0.1:#{port}" <> path, options)
      end

    assert {:ok, response} = result

    assert response.status == 200
    assert response.body =~ "<Connect><Stream"
    assert_receive {:test_twilio_answer, _request}, 1_000
    assert {:ok, page} = Calls.list_calls(fixture.principal, fixture.options)
    assert [%{id: call_id, flow_id: id, state: :admitting}] = page.calls
    assert id == pair.incoming.flow_id
    assert {:ok, call} = Calls.fetch_call(fixture.tenant.key, call_id, fixture.options)
    # The webhook binds the room before the participant opens its media socket.
    assert {:ok, monitor} =
             CallEngine.monitor_room(fixture.tenant.key, call.room_id, call.incarnation_id)

    cleanup(fixture.tenant.key)
    assert_receive {:DOWN, ^monitor, :process, _room, _reason}, 5_000
    assert_receive {:test_twilio_end_leg, _request}, 5_000
  end

  defp monitor_call(fixture, call) do
    human = Map.fetch!(call.plan.participants, call.plan.entry_caller)

    assert {:ok, participant} =
             CallEngine.participant_snapshot(
               fixture.tenant.key,
               call.room_id,
               human.participant_id
             )

    assert {:ok, monitor} =
             CallEngine.monitor_room(fixture.tenant.key, call.room_id, participant.incarnation_id)

    monitor
  end

  defp live_fixture(context, media_socket \\ Vxpipe.Gateway.TestObservedTelephonySocket) do
    handler = make_ref()

    :ok =
      :telemetry.attach_many(
        handler,
        [
          [:vxpipe, :telephony, :command, :rejected],
          [:vxpipe, :telephony, :webhook, :failed],
          [:vxpipe, :call_engine, :provider, :failure],
          [:vxpipe, :providers, :google, :sts, :failure],
          [:vxpipe, :call_engine, :transfer, :phase, :stop],
          Vxpipe.Gateway.Telemetry.request_stop_event(),
          [:vxpipe, :test, :telephony, :socket]
        ],
        &__MODULE__.observe_live_boundary/4,
        self()
      )

    on_exit(fn -> :telemetry.detach(handler) end)

    settings = %{
      public_url: System.fetch_env!("TELEPHONY_TEST_PUBLIC_URL"),
      application_id: System.fetch_env!("TELNYX_APP_ID"),
      # Twilio is optional: `bin/livetests` exports its number only when Twilio is usable.
      account_sid: System.get_env("TWILIO_ACCOUNT_SID"),
      auth_token: System.get_env("TWILIO_AUTH_TOKEN"),
      telnyx_key: System.fetch_env!("TELNYX_API_KEY"),
      public_key: System.fetch_env!("TELNYX_PUBLIC_KEY"),
      gemini_key: System.fetch_env!("GEMINI_API_KEY"),
      deepgram_key: System.fetch_env!("DEEPGRAM_API_KEY"),
      openai_key: System.get_env("OPENAI_API_KEY"),
      numbers:
        %{
          "telnyx" => System.fetch_env!("TELNYX_TEST_FROM"),
          "telnyx-b" => System.fetch_env!("TELNYX_TEST_TO"),
          "twilio" => System.get_env("TWILIO_TEST_FROM")
        }
        |> Map.reject(fn {_endpoint, number} -> is_nil(number) end)
    }

    track_live_calls(context, settings)

    original = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    on_exit(fn ->
      Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, original)
    end)

    configured = ConfiguredTelephonyFixture.engine_settings(original)

    Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, configured)

    managed? =
      context[:live_telephony_handset_recovery_transfer] == true or
        context[:live_telephony_automated_recovery_transfer] == true

    options =
      if managed?,
        do:
          Keyword.put(
            context.options,
            :recording,
            Vxpipe.Console.Test.LocalRecordingStore.settings()
          ),
        else: context.options

    fixture =
      if context[:live_telephony_handset_recovery_transfer],
        do: ConfiguredTelephonyFixture.new_handset(options, settings),
        else: ConfiguredTelephonyFixture.new(options, settings)

    on_exit(fn -> cleanup(fixture.tenant.key) end)
    start_live_endpoint(fixture, media_socket, managed?)
  end

  defp track_live_calls(context, settings) do
    cleanup_scope =
      LiveTelephonyCallCleanup.open(context.carrier_cleanup, Map.values(settings.numbers))

    on_exit(fn ->
      assert :ok = LiveTelephonyCallCleanup.close(cleanup_scope, context.carrier_cleanup)
    end)
  end

  defp start_live_endpoint(fixture, media_socket, managed?) do
    settings = fixture.settings
    port = System.fetch_env!("TELEPHONY_TEST_PORT") |> String.to_integer()

    endpoint_options =
      ConfiguredTelephonyFixture.endpoint_options(fixture, %{
        telnyx: LiveTelephonyAdapter,
        twilio: LiveTelephonyAdapter
      })
      |> Keyword.update!(
        :telephony,
        &Keyword.merge(&1,
          twilio_media_socket: media_socket,
          media_socket: media_socket,
          usage_repository: Keyword.fetch!(fixture.options, :usage_repository),
          call_repository: Keyword.fetch!(fixture.options, :call_repository)
        )
      )

    endpoint_options =
      Vxpipe.Gateway.Application.http_options(
        http: endpoint_options,
        managed_cleanup: [enabled: managed?]
      )

    start_supervised!(
      {Bandit,
       plug:
         {Vxpipe.Gateway.TestObservedTelephonyEndpoint,
          [endpoint_options: endpoint_options, observer: self()]},
       ip: :loopback,
       port: port,
       startup_log: false}
    )

    # Probe public relay addresses rather than split DNS's private tailnet route.
    # Readiness retries never submit a carrier call; the dial POST never retries.
    endpoint = settings.public_url |> PublicTelephonyEndpoint.resolve() |> await_public_endpoint()
    %{fixture | settings: Map.put(fixture.settings, :endpoint, endpoint)}
  end

  defp submit(fixture, publication, to \\ nil) do
    path =
      "/api/tenants/#{fixture.tenant.key}/flows/#{publication.flow_id}/calls"

    assert {:ok, response} =
             PublicTelephonyEndpoint.request(fixture.settings.endpoint, :post, path,
               headers: [{"authorization", "Bearer " <> fixture.key.secret}],
               json: if(to, do: %{"to" => to}, else: %{}),
               retry: false,
               receive_timeout: 60_000
             )

    if response.status != 201 do
      rejection =
        receive do
          {:live_carrier_rejection, measurements, metadata} -> {measurements, metadata}
        after
          0 -> :no_provider_rejection_observed
        end

      assert {:ok, page} = Calls.list_calls(fixture.principal, fixture.options)

      outcomes =
        Enum.map(page.calls, fn call ->
          %{
            state: call.state,
            outgoing_outcome: call.outgoing_outcome,
            submitted?: not is_nil(call.dial_submitted_at)
          }
        end)

      flunk(
        "outgoing API returned #{response.status}; bounded rejection #{inspect(rejection)}; stored outcomes #{inspect(outcomes)}"
      )
    end

    id = response.body["call"]["id"]
    assert {:ok, call} = Calls.fetch_call(fixture.tenant.key, id, fixture.options)
    call
  end

  def observe_live_boundary(
        [:vxpipe, :providers, :google, :sts, :failure],
        _measurements,
        metadata,
        observer
      ) do
    send(observer, {:live_provider_failure, Map.take(metadata, [:stage, :reason])})
  end

  def observe_live_boundary(
        [:vxpipe, :call_engine, :provider, :failure],
        _measurements,
        metadata,
        observer
      ) do
    send(
      observer,
      {:live_provider_failure, Map.take(metadata, [:capability, :provider, :category])}
    )
  end

  def observe_live_boundary(
        [:vxpipe, :telephony, :webhook, :failed],
        measurements,
        metadata,
        observer
      ) do
    send(observer, {:live_webhook_failure, measurements, metadata})
  end

  def observe_live_boundary(
        [:vxpipe, :call_engine, :transfer, :phase, :stop],
        measurements,
        metadata,
        observer
      ) do
    duration = System.convert_time_unit(measurements.duration, :native, :millisecond)
    send(observer, {:live_transfer_phase, Map.take(metadata, [:phase, :outcome]), duration})
  end

  def observe_live_boundary(
        [:vxpipe, :telephony, :command, :rejected],
        measurements,
        metadata,
        observer
      ) do
    send(
      observer,
      {:live_carrier_rejection, Map.take(measurements, [:http_status]),
       Map.take(metadata, [:provider, :operation, :error_code])}
    )
  end

  def observe_live_boundary(
        [:vxpipe, :test, :telephony, :socket],
        _measurements,
        metadata,
        observer
      ) do
    send(observer, {:live_socket_result, metadata})
  end

  def observe_live_boundary(_http_event, _measurements, metadata, observer) do
    send(observer, {:live_http_result, Map.take(metadata, [:operation, :outcome, :status])})
  end

  defp await_public_endpoint(endpoints) do
    Enum.with_index(endpoints, 1)
    |> Enum.each(fn {endpoint, index} ->
      result = PublicTelephonyEndpoint.request(endpoint, :get, "/healthz", receive_timeout: 3_000)

      diagnostic =
        case result do
          {:ok, response} ->
            %{http_status: response.status}

          {:error, %Req.TransportError{reason: reason}} when is_atom(reason) ->
            %{transport: reason}

          _other ->
            :unavailable
        end

      IO.puts("Public relay #{index} initial health: #{inspect(diagnostic)}")
    end)

    await("every public Funnel relay to serve health before dialing", 30_000, fn ->
      if PublicTelephonyEndpoint.ready?(endpoints), do: List.first(endpoints)
    end)
  end

  defp remote_phrase?(fixture, call, phrase) do
    human = Map.fetch!(call.plan.participants, call.plan.entry_caller)
    assert {:ok, facts} = Calls.fetch_call_facts(fixture.principal, call.id, fixture.options)

    Enum.any?(facts, fn fact ->
      text =
        Map.get(fact.payload, "text", "")
        |> String.downcase()
        |> String.replace(~r/[^a-z0-9]+/, " ")

      fact.kind == :participant_transcription_final and
        fact.participant_id == human.participant_id and
        String.contains?(" " <> text <> " ", " " <> phrase <> " ")
    end)
  end

  # Synthetic test phrases only: what one room transcribed from its remote party, in order.
  defp print_heard(fixture, call, label) do
    assert {:ok, facts} = Calls.fetch_call_facts(fixture.principal, call.id, fixture.options)

    heard =
      facts
      |> Enum.filter(
        &(&1.kind in [
            :participant_transcription_final,
            :agent_turn_completed,
            :agent_turn_interrupted
          ])
      )
      |> Enum.map(fn fact ->
        {DateTime.to_time(fact.occurred_at), fact.kind,
         Map.get(fact.payload, "text") || Map.get(fact.payload, "outcome")}
      end)

    IO.puts("Live #{label}: #{inspect(heard, limit: 40, printable_limit: 400)}")
  end

  # Every 30 s: both calls still running and the phone heard a Ping within the last minute.
  defp watch_long_session(fixture, outgoing, incoming, started, duration_ms) do
    elapsed = System.monotonic_time(:millisecond) - started

    for call <- [outgoing, incoming] do
      assert {:ok, current} = Calls.fetch_call(fixture.tenant.key, call.id, fixture.options)
      assert current.state == :running, "call #{call.id} is #{current.state} after #{elapsed} ms"
    end

    assert recent_phrase?(fixture, incoming, "ping", 60),
           "the phone heard no Ping in the last 60 s after #{elapsed} ms"

    IO.puts(
      "Live STS long session: #{div(elapsed, 1_000)} s; both calls running; recent Ping heard"
    )

    if elapsed < duration_ms do
      wait_ms = min(30_000, duration_ms - elapsed)
      reference = make_ref()
      Process.send_after(self(), {:long_session_check, reference}, wait_ms)

      receive do
        {:long_session_check, ^reference} -> :ok
      end

      watch_long_session(fixture, outgoing, incoming, started, duration_ms)
    end
  end

  defp remote_finals(fixture, call) do
    human = Map.fetch!(call.plan.participants, call.plan.entry_caller)
    assert {:ok, facts} = Calls.fetch_call_facts(fixture.principal, call.id, fixture.options)

    Enum.filter(
      facts,
      &(&1.kind == :participant_transcription_final and
          &1.participant_id == human.participant_id)
    )
  end

  defp heard?(fact, phrase) do
    text = fact.payload |> Map.get("text", "") |> String.downcase()
    String.contains?(text, phrase)
  end

  defp recent_phrase?(fixture, call, phrase, seconds) do
    since = DateTime.add(DateTime.utc_now(), -seconds, :second)

    fixture
    |> remote_finals(call)
    |> Enum.any?(&(heard?(&1, phrase) and DateTime.compare(&1.occurred_at, since) == :gt))
  end

  defp count_phrase(fixture, call, phrase),
    do: fixture |> remote_finals(call) |> Enum.count(&heard?(&1, phrase))

  # Synthetic test phrases only: how one room's call ended and its last few facts.
  defp print_session_end(fixture, call, label) do
    assert {:ok, current} = Calls.fetch_call(fixture.tenant.key, call.id, fixture.options)
    assert {:ok, facts} = Calls.fetch_call_facts(fixture.principal, call.id, fixture.options)

    tail =
      facts
      |> Enum.reject(
        &(&1.kind in [:usage_observed, :agent_output_delivery_progressed, :accepted_input])
      )
      |> Enum.take(-24)
      |> Enum.map(fn fact ->
        detail =
          Map.get(fact.payload, "text") || Map.get(fact.payload, "reason") ||
            Map.get(fact.payload, "outcome")

        {DateTime.to_time(fact.occurred_at), fact.kind, detail}
      end)

    IO.puts("Live #{label}: state #{current.state}; last facts")
    Enum.each(tail, &IO.puts("  #{inspect(&1, printable_limit: 200)}"))
  end

  defp barge_in_observed?(fixture, outgoing, _incoming, "google") do
    assert {:ok, facts} = Calls.fetch_call_facts(fixture.principal, outgoing.id, fixture.options)
    Enum.any?(facts, &(&1.kind == :agent_turn_interrupted))
  end

  defp barge_in_observed?(fixture, outgoing, incoming, "openai"),
    do: overlapped?(fixture, outgoing) or overlapped?(fixture, incoming)

  defp overlapped?(fixture, call) do
    assert {:ok, facts} = Calls.fetch_call_facts(fixture.principal, call.id, fixture.options)

    Enum.any?(
      facts,
      &(&1.kind == :agent_turn_completed and &1.payload["outcome"] == "overlapped")
    )
  end

  defp diagnose_media(fixture, call, direction) do
    assert {:ok, current} = Calls.fetch_call(fixture.tenant.key, call.id, fixture.options)
    assert {:ok, facts} = Calls.fetch_call_facts(fixture.principal, call.id, fixture.options)
    human = Map.fetch!(call.plan.participants, call.plan.entry_caller)

    joined? =
      match?(
        {:ok, _},
        CallEngine.participant_snapshot(
          fixture.tenant.key,
          call.room_id,
          human.participant_id
        )
      )

    remote_words =
      facts
      |> Enum.filter(
        &(&1.kind == :participant_transcription_final and
            &1.participant_id == human.participant_id)
      )
      |> Enum.flat_map(fn fact ->
        Map.get(fact.payload, "text", "") |> String.downcase() |> String.split(~r/[^a-z0-9]+/)
      end)
      |> MapSet.new()

    diagnostic = %{
      state: current.state,
      outgoing_outcome: current.outgoing_outcome,
      human_joined?: joined?,
      mixer: mixer_stats(current.incarnation_id),
      fact_counts: Enum.frequencies_by(facts, & &1.kind),
      heard_words:
        Map.new(
          ["private", "destination", "check", "alpha", "bravo", "delta"],
          fn word ->
            {word, MapSet.member?(remote_words, word)}
          end
        )
    }

    IO.puts("Live #{direction} bounded media evidence: #{inspect(diagnostic)}")
    IO.puts("Live speech provider failures: #{inspect(provider_failure_counts([]))}")
    IO.puts("Live webhook failures: #{inspect(webhook_failure_counts([]))}")
    IO.puts("Live HTTP boundary counts: #{inspect(http_boundary_counts([]))}")
    IO.puts("Live socket boundary counts: #{inspect(socket_boundary_counts([]))}")
    IO.puts("Live transfer phase evidence: #{inspect(transfer_phase_evidence([]))}")
  end

  defp mixer_stats(incarnation_id) when is_binary(incarnation_id) do
    case Vxpipe.CallEngine.RoomMixer.whereis(incarnation_id) do
      nil -> {:error, :closed}
      mixer -> Vxpipe.CallEngine.RoomMixer.stats(mixer)
    end
  end

  defp mixer_stats(_incarnation_id), do: {:error, :not_started}

  defp transfer_phase_evidence(results) do
    receive do
      {:live_transfer_phase, metadata, duration} ->
        transfer_phase_evidence([{metadata, duration} | results])
    after
      0 -> Enum.reverse(results)
    end
  end

  defp provider_failure_counts(results) do
    receive do
      {:live_provider_failure, metadata} -> provider_failure_counts([metadata | results])
    after
      0 -> Enum.frequencies(results)
    end
  end

  defp webhook_failure_counts(results) do
    receive do
      {:live_webhook_failure, measurements, metadata} ->
        webhook_failure_counts([{metadata, measurements} | results])
    after
      0 -> Enum.frequencies(results)
    end
  end

  defp http_boundary_counts(results) do
    receive do
      {:live_http_result, metadata} -> http_boundary_counts([metadata | results])
    after
      0 -> Enum.frequencies(results)
    end
  end

  defp socket_boundary_counts(results) do
    receive do
      {:live_socket_result, metadata} ->
        socket_boundary_counts([metadata | results])

      {:test_media_signature, variants} ->
        socket_boundary_counts([%{signature_variants: variants} | results])
    after
      0 -> Enum.frequencies(results)
    end
  end

  defp ended?(fixture, id) do
    assert {:ok, call} = Calls.fetch_call(fixture.tenant.key, id, fixture.options)
    assert {:ok, facts} = Calls.fetch_call_facts(fixture.principal, id, fixture.options)
    call.state == :ended and Enum.any?(facts, &(&1.kind == :archive_stream_closed))
  end

  defp require_twilio! do
    System.get_env("TWILIO_TEST_FROM") ||
      flunk(
        "Twilio is unavailable (bin/livetests could not resolve this machine's Twilio number); " <>
          "Telnyx-only telephony tests do not need it"
      )
  end

  defp await(label, timeout, operation),
    do: await_until(label, System.monotonic_time(:millisecond) + timeout, operation)

  defp await_until(label, deadline, operation) do
    case operation.() do
      value when value not in [nil, false] ->
        value

      _pending ->
        remaining = deadline - System.monotonic_time(:millisecond)

        assert remaining > 0,
               "live acceptance timed out waiting for #{label}; no automatic redial"

        reference = make_ref()
        Process.send_after(self(), {:live_telephony_poll, reference}, min(100, remaining))

        receive do
          {:live_telephony_poll, ^reference} -> await_until(label, deadline, operation)
        after
          remaining -> flunk("live acceptance timer expired for #{label}")
        end
    end
  end

  defp cleanup(tenant) do
    authorities =
      Registry.select(Vxpipe.CallEngine.RoomRegistry, [{{{tenant, :_}, :"$1", :_}, [], [:"$1"]}])

    Enum.each(authorities, &stop_authority/1)
  end

  defp stop_room(tenant, room) do
    case Registry.lookup(Vxpipe.CallEngine.RoomRegistry, {tenant, room}) do
      [{authority, _}] -> stop_authority(authority)
      [] -> :ok
    end
  end

  defp stop_authority(authority) do
    GenServer.stop(authority, :shutdown, 5_000)
  catch
    :exit, {:noproc, _call} -> :ok
  end

  defp synthetic_inventory(snapshot, %{search: search, page: nil}) do
    numbers =
      for {endpoint, number} <- synthetic_settings().numbers,
          number == search,
          endpoint in [snapshot.service.provider, snapshot.service.provider <> "-b"],
          do: %{number: number}

    {:ok, %{numbers: numbers, next_page: nil}}
  end

  defp synthetic_settings do
    %{
      public_url: "https://telephony.example.test",
      application_id: "synthetic-application",
      account_sid: "AC00000000000000000000000000000000",
      auth_token: "synthetic-private-token",
      telnyx_key: "synthetic-private-telnyx",
      public_key: Base.encode64(<<1::256>>),
      gemini_key: "synthetic-private-gemini",
      deepgram_key: "synthetic-private-deepgram",
      numbers: %{
        "twilio" => "+15550001001",
        "telnyx" => "+15550001002",
        "telnyx-b" => "+15550001003"
      }
    }
  end
end
