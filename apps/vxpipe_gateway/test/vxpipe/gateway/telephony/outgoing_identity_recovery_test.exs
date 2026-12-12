defmodule Vxpipe.Gateway.Telephony.OutgoingIdentityRecoveryTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine.Telephony.{Event, OutboundLegRequest}
  alias Vxpipe.Gateway.Telephony.{ConfiguredService, LegSupervisor, MediaAdmission, OutgoingLeg}

  setup do
    media_admission = start_supervised!({MediaAdmission, name: nil})
    leg_id = "identity-#{System.unique_integer([:positive, :monotonic])}"
    on_exit(fn -> LegSupervisor.stop_outgoing(leg_id) end)
    %{leg_id: leg_id, media_admission: media_admission}
  end

  for {provider, message} <- [{:telnyx, :test_telephony_dial}, {:twilio, :test_twilio_dial}] do
    test "#{provider} uses different initial and transfer caller IDs on the same service", c do
      service = dial_service(unquote(provider))

      initial = %{
        request()
        | purpose: :initial,
          room_owner: self(),
          attempt_id: make_ref(),
          from: service.outbound_number
      }

      staff = %{request() | participant_id: "staff", from: "+15550001011"}

      for {suffix, request} <- [{"initial", initial}, {"staff", staff}] do
        id = c.leg_id <> suffix

        assert {:ok, leg} =
                 LegSupervisor.start_outgoing(
                   LegSupervisor,
                   id,
                   request,
                   service,
                   c.media_admission
                 )

        on_exit(fn -> LegSupervisor.stop_outgoing(id) end)
        assert :ok = OutgoingLeg.await(leg, 1_000)
        assert_receive {unquote(message), command}
        assert command.from == request.from
        assert command.to == request.to
        # The adapter fixture uses fixed carrier IDs for its one active call.
        :ok = LegSupervisor.stop_outgoing(id)
      end
    end
  end

  defp dial_service(:telnyx), do: service(self(), [])

  defp dial_service(:twilio),
    do:
      service(self(),
        provider: :twilio,
        provider_connection_id: nil,
        public_key: nil,
        api_key: nil,
        account_sid: "AC00000000000000000000000000000000",
        auth_token: "observer:#{:erlang.pid_to_list(self())}",
        adapter: Vxpipe.Gateway.TestTwilioTelephonyAdapter
      )

  test "a service without a default number still dials request.from", c do
    service = service(self(), outbound_number: nil)

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               c.leg_id,
               request(),
               service,
               c.media_admission
             )

    assert :ok = OutgoingLeg.await(leg, 1_000)
    assert_receive {:test_telephony_dial, %{from: "+15550001000"}}
  end

  test "a different From with matching carrier ids is rejected after submission", c do
    service = service(self(), [])
    leg = start_accepted_leg(c, service)

    mismatched = %{
      outgoing_event(c.leg_id)
      | from: "+15550009999",
        kind: :ended,
        end_reason: :hangup
    }

    assert {:error, :telephony_leg_mismatch} = OutgoingLeg.dispatch(leg, mismatched, 1_000)
    refute_received {:test_telephony_end_leg, _}
  end

  test "an addressless early answered event is buffered and later adopted", c do
    service = service(self(), api_key: "blocked:#{:erlang.pid_to_list(self())}")
    request = %{request() | purpose: :initial, room_owner: self(), attempt_id: make_ref()}

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               c.leg_id,
               request,
               service,
               c.media_admission
             )

    assert_receive {:test_telephony_dial_pending, adapter}, 1_000
    on_exit(fn -> send(adapter, :release_test_telephony_dial) end)

    addressless = %Event{
      kind: :answered,
      provider: :telnyx,
      provider_event_id: "event-answered-early",
      provider_connection_id: "voice-application-1",
      provider_call_control_id: "outbound-call-control",
      provider_call_leg_id: "outbound-call-leg",
      provider_call_session_id: "outbound-call-session",
      occurred_at: ~U[2026-09-11 14:30:00Z],
      occurred_at_provenance: :provider_reported
    }

    assert :ok = OutgoingLeg.dispatch(leg, addressless, 200)
    send(adapter, :release_test_telephony_dial)
    assert :ok = OutgoingLeg.await(leg, 1_000)
    token = request.attempt_id

    # The buffered addressless answer correlates once the dial settles.
    assert_receive {:vxpipe_outbound_leg, ^token, ^leg, :answered}, 1_000
  end

  test "a linked recovery peer dials the destination outbound_from with no service default", c do
    service = service(self(), outbound_number: nil)
    caller = %{caller_binding() | provider_connection_id: "voice-application-1"}

    participant = %{
      participant_id: "participant-support",
      connection: %{service: "telnyx-primary", number: "+15550001002"},
      outbound_from: "+15550001011",
      telephony_service: service.identity.service_reference
    }

    request = %OutboundLegRequest{
      tenant_id: "tenantkey1234567",
      actor_id: "actor-outbound",
      call_id: "call-outbound",
      room_id: "room-outbound",
      incarnation_id: "rinc-outbound",
      participant_id: "participant-support",
      service_id: "telnyx-primary",
      service_reference: service.identity.service_reference,
      from: "+15550001011",
      to: "+15550001002"
    }

    args = %{
      id: "peer-#{c.leg_id}",
      parent: self(),
      request: request,
      service: service,
      caller: caller,
      cleanup: nil
    }

    # The request carries the resolved destination caller ID, not a service default.
    assert request.from == participant.outbound_from

    peer = start_supervised!({Vxpipe.Gateway.Telephony.CallerRecoveryPeer, args})
    Vxpipe.Gateway.Telephony.CallerRecoveryPeer.dial(peer)
    assert_receive {:test_linked_dial, %{from: "+15550001011", to: "+15550001002"}}
  end

  test "a linked callback with a wrong From is rejected", c do
    service = service(self(), [])
    caller = caller_binding()

    request = %{
      request()
      | from: "+15550001010",
        to: "+15550001002",
        service_id: "telnyx-primary"
    }

    args = %{
      id: "peer-#{c.leg_id}",
      parent: self(),
      request: request,
      service: service,
      caller: caller,
      cleanup: nil
    }

    peer = start_supervised!({Vxpipe.Gateway.Telephony.CallerRecoveryPeer, args})
    Vxpipe.Gateway.Telephony.CallerRecoveryPeer.dial(peer)
    assert_receive {:test_linked_dial, _}

    good = %Event{
      kind: :outgoing,
      provider: :telnyx,
      provider_event_id: "event-peer",
      provider_connection_id: "voice-application-1",
      provider_call_control_id: "peer-control",
      provider_call_leg_id: "peer-leg",
      provider_call_session_id: "inbound-call-session",
      leg_id: "peer-#{c.leg_id}",
      occurred_at: ~U[2026-09-11 15:00:05Z],
      occurred_at_provenance: :provider_reported,
      from: "+15550001010",
      to: "+15550001002"
    }

    wrong = %{good | from: "+15550009999", provider_event_id: "event-peer-wrong"}

    assert {:error, :telephony_leg_mismatch} =
             GenServer.call(peer, {:event, wrong}, 1_000)

    assert :ok = GenServer.call(peer, {:event, good}, 1_000)
  end

  test "a recovery peer rejects a foreign session and caller leg reuse", c do
    service = service(self(), [])
    caller = caller_binding()
    request = %{request() | from: "+15550001010", to: "+15550001002"}

    args = %{
      id: "peer-#{c.leg_id}",
      parent: self(),
      request: request,
      service: service,
      caller: caller,
      cleanup: nil
    }

    peer = start_supervised!({Vxpipe.Gateway.Telephony.CallerRecoveryPeer, args})
    Vxpipe.Gateway.Telephony.CallerRecoveryPeer.dial(peer)
    assert_receive {:test_linked_dial, _}

    base = %Event{
      kind: :outgoing,
      provider: :telnyx,
      provider_event_id: "event-peer",
      provider_connection_id: "voice-application-1",
      provider_call_control_id: "peer-control",
      provider_call_leg_id: "peer-leg",
      provider_call_session_id: "inbound-call-session",
      leg_id: "peer-#{c.leg_id}",
      occurred_at: ~U[2026-09-11 15:00:05Z],
      occurred_at_provenance: :provider_reported,
      from: "+15550001010",
      to: "+15550001002"
    }

    foreign = %{base | provider_call_session_id: "foreign-session", provider_event_id: "foreign"}
    reuse_leg = %{base | provider_call_leg_id: "inbound-call-leg", provider_event_id: "reuse-leg"}

    reuse_control = %{
      base
      | provider_call_control_id: "inbound-call-control",
        provider_event_id: "reuse-control"
    }

    assert {:error, :telephony_leg_mismatch} = GenServer.call(peer, {:event, foreign}, 1_000)
    assert {:error, :telephony_leg_mismatch} = GenServer.call(peer, {:event, reuse_leg}, 1_000)

    assert {:error, :telephony_leg_mismatch} =
             GenServer.call(peer, {:event, reuse_control}, 1_000)

    assert :ok = GenServer.call(peer, {:event, base}, 1_000)
  end

  test "recovery falls back to the callback prompt on runtime number collisions" do
    service = service(self(), outbound_number: "+15550001009")

    plan = %{
      participants: %{
        "caller" => %{
          kind: :human,
          telephony_service: make_ref(),
          participant_id: "caller-id"
        },
        "support" => %{
          kind: :human,
          telephony_service: nil,
          participant_id: "support-id",
          connection: %{mode: :dial, number: "+15550001002"},
          outbound_from: "+15550001010"
        }
      },
      transfer_policy: %{recovery_destination: "support"}
    }

    shared = get_in(plan, [:participants, "caller", :telephony_service])
    plan = put_in(plan, [:participants, "support", :telephony_service], shared)

    base_state = %{
      claim: %{call: %{plan: plan}, participant_ref: "caller"},
      service: service,
      initial_event: %{from: "+15550001001", to: "+15550001000"}
    }

    # Valid destination with no collision returns the participant.
    assert %{participant_id: "support-id"} =
             Vxpipe.Gateway.Telephony.CallerRecovery.recovery_destination(base_state)

    # A destination To equal to the original caller falls back.
    collided_caller =
      put_in(
        base_state,
        [:claim, :call, :plan, :participants, "support", :connection, :number],
        "+15550001001"
      )

    assert nil == Vxpipe.Gateway.Telephony.CallerRecovery.recovery_destination(collided_caller)

    # A destination To equal to the resolved from falls back.
    collided_from =
      put_in(
        base_state,
        [:claim, :call, :plan, :participants, "support", :connection, :number],
        "+15550001010"
      )

    assert nil == Vxpipe.Gateway.Telephony.CallerRecovery.recovery_destination(collided_from)

    # A destination To equal to the configured service outbound number falls back.
    collided_service =
      put_in(
        base_state,
        [:claim, :call, :plan, :participants, "support", :connection, :number],
        "+15550001009"
      )

    assert nil == Vxpipe.Gateway.Telephony.CallerRecovery.recovery_destination(collided_service)

    # No service outbound number still permits a valid destination.
    no_default = %{service | outbound_number: nil}

    assert %{participant_id: "support-id"} =
             Vxpipe.Gateway.Telephony.CallerRecovery.recovery_destination(%{
               base_state
               | service: no_default
             })
  end

  defp ended_event(reason) do
    %Event{
      kind: :ended,
      provider: :telnyx,
      provider_event_id: "event-ended-#{reason}",
      provider_connection_id: "voice-application-1",
      provider_call_control_id: "outbound-call-control",
      provider_call_leg_id: "outbound-call-leg",
      provider_call_session_id: "outbound-call-session",
      occurred_at: ~U[2026-09-11 14:30:00Z],
      occurred_at_provenance: :provider_reported,
      end_reason: reason
    }
  end

  defp start_accepted_leg(context, service) do
    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request(),
               service,
               context.media_admission
             )

    assert :ok = OutgoingLeg.await(leg, 1_000)
    assert_receive {:test_telephony_dial, _}
    leg
  end

  defp caller_binding do
    %{
      provider_connection_id: "voice-application-1",
      provider_call_control_id: "inbound-call-control",
      provider_call_leg_id: "inbound-call-leg",
      provider_call_session_id: "inbound-call-session",
      cleanup_binding: nil
    }
  end

  defp request do
    %OutboundLegRequest{
      tenant_id: "tenantkey1234567",
      actor_id: "actor-outbound",
      call_id: "call-outbound",
      room_id: "room-outbound",
      incarnation_id: "rinc-outbound",
      participant_id: "participant-support",
      service_id: "telnyx-primary",
      service_reference:
        Vxpipe.Gateway.TestTelephonyServiceRepository.reference(service_options(self())),
      from: "+15550001000",
      to: "+15550001001"
    }
  end

  defp outgoing_event(leg_id) do
    %Event{
      kind: :outgoing,
      provider: :telnyx,
      provider_event_id: "event-outgoing",
      provider_connection_id: "voice-application-1",
      provider_call_control_id: "outbound-call-control",
      provider_call_leg_id: "outbound-call-leg",
      provider_call_session_id: "outbound-call-session",
      leg_id: leg_id,
      occurred_at: ~U[2026-09-11 13:45:00Z],
      occurred_at_provenance: :provider_reported,
      from: "+15550001000",
      to: "+15550001001"
    }
  end

  defp service(observer, overrides) do
    assert {:ok, service} =
             ConfiguredService.new(service_options(observer, overrides))

    %{
      service
      | identity: %{
          service.identity
          | service_reference:
              Vxpipe.Gateway.TestTelephonyServiceRepository.reference(
                service_options(observer, overrides)
              )
        }
    }
  end

  defp service_options(observer, overrides \\ []) do
    Keyword.merge(
      [
        id: "telnyx-primary",
        ingress_key: "outbound_ingress",
        scope: {:tenant, "tenantkey1234567"},
        provider: :telnyx,
        provider_connection_id: "voice-application-1",
        public_key: Base.encode64(:binary.copy(<<1>>, 32)),
        api_key: "observer:#{:erlang.pid_to_list(observer)}",
        outbound_number: "+15550001000",
        public_base_url: "https://voice.example.test/voice",
        adapter: Vxpipe.Gateway.TestTelephonyAdapter
      ],
      overrides
    )
  end
end
