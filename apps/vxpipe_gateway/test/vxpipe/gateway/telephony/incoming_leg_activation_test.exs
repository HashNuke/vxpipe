defmodule Vxpipe.Gateway.Telephony.IncomingLegActivationTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Gateway.Telephony.{
    ConfiguredService,
    IncomingLegActivation,
    IncomingLegActivationResult,
    MediaAdmission
  }

  alias Vxpipe.Gateway.TestTelephonyCallBackend

  setup do
    backend = start_supervised!({TestTelephonyCallBackend, observer: self()})
    admission = start_supervised!({MediaAdmission, name: nil})
    leg = start_supervised!({Task, fn -> receive do: (:stop -> :ok) end})

    %{admission: admission, claim: TestTelephonyCallBackend.claim(backend), leg: leg}
  end

  test "direct answer bypasses socket admission and webhook endpoints", context do
    assert {:ok, service} =
             ConfiguredService.new(
               id: "primary-phone",
               ingress_key: "ingress_telnyx_primary",
               scope: {:tenant, "AAAAAAAAAAAAAAAA"},
               provider: :telnyx,
               provider_connection_id: "voice-application-1",
               connection_type: :memory
             )

    assert {:error, :telephony_service_mismatch} =
             IncomingLegActivation.identify(service, context.claim, "inc", context.leg)

    claim = %{
      context.claim
      | connection_type: "memory",
        remote_attempt_id: "attempt",
        provider_call_leg_id: nil,
        provider_event_id: nil
    }

    assert {:ok, prepared} =
             IncomingLegActivation.prepare(service, claim, "inc", context.leg,
               media_admission: :forbidden
             )

    assert is_nil(prepared.request.media_url)
    assert prepared.request.leg.remote_attempt_id == claim.remote_attempt_id
    assert {:ok, %{submission: %{status: :accepted}}} = IncomingLegActivation.submit(prepared)
  end

  test "identity retains one usage attempt before media preparation", context do
    assert {:ok, identity} =
             IncomingLegActivation.identify(
               service("accept"),
               context.claim,
               "rinc_retained",
               context.leg,
               leg_id: fn -> "tleg-retained" end,
               usage_reporter: {Vxpipe.Gateway.TestUsageReporter, self()}
             )

    assert_receive {:test_usage_observations, [started]}
    assert identity.usage.observations == [started]
    refute_received {:test_telephony_answer, _}

    assert {:ok, prepared} =
             IncomingLegActivation.prepare_identity(identity,
               media_admission: context.admission,
               leg_id: fn -> flunk("preparation must reuse the retained identity") end
             )

    assert prepared.binding == identity.binding
    assert prepared.usage == identity.usage
    assert prepared.request.leg.leg_id == "tleg-retained"
    refute_received {:test_usage_observations, _}
    refute_received {:test_telephony_answer, _}
  end

  test "cancelling an identified unprepared leg retains its local and carrier identities",
       context do
    configured = service("accept")

    assert {:ok, identity} =
             IncomingLegActivation.identify(configured, context.claim, "rinc_cancel", context.leg,
               leg_id: fn -> "tleg-cancel-before-answer" end
             )

    event = %Vxpipe.CallEngine.Telephony.Event{
      kind: :incoming,
      provider: context.claim.provider,
      provider_call_control_id: context.claim.provider_call_control_id,
      provider_call_leg_id: context.claim.provider_call_leg_id
    }

    assert {:ok, _submission} =
             Vxpipe.Gateway.IncomingCallAdmission.end_leg(
               configured,
               event,
               identity,
               :admission_cancelled
             )

    assert_receive {:test_telephony_end_leg, request}
    assert request.leg.leg_id == "tleg-cancel-before-answer"
    assert request.leg.provider_call_control_id == context.claim.provider_call_control_id
    refute_received {:test_telephony_answer, _}
  end

  test "identity rejects a mismatched service before allocating or reporting usage", context do
    claim = %{context.claim | service: "another-service"}

    assert {:error, :telephony_service_mismatch} =
             IncomingLegActivation.identify(
               service("accept"),
               claim,
               "rinc_retained",
               context.leg,
               leg_id: fn -> flunk("invalid service must not allocate an identity") end,
               usage_reporter: {Vxpipe.Gateway.TestUsageReporter, self()}
             )

    refute_received {:test_usage_observations, _}
    refute_received {:test_telephony_answer, _}
  end

  test "preparation retains exact answer context without submitting to the carrier", context do
    configured = service("accept")

    assert {:ok, prepared} =
             IncomingLegActivation.prepare(
               configured,
               context.claim,
               "rinc_prepared",
               context.leg,
               media_admission: context.admission,
               leg_id: fn -> "tleg-prepared" end,
               usage_reporter: {Vxpipe.Gateway.TestUsageReporter, self()}
             )

    refute_received {:test_telephony_answer, _}
    assert prepared.service == configured
    assert prepared.media_admission == context.admission
    assert prepared.binding.leg == context.leg
    assert prepared.binding.incarnation_id == "rinc_prepared"
    assert prepared.binding.provider_call_control_id == context.claim.provider_call_control_id
    assert prepared.request.leg.leg_id == "tleg-prepared"
    assert prepared.request.media_url == prepared.media_url
    assert prepared.usage.attempt.attempt_id == "tleg-prepared"
    assert_receive {:test_usage_observations, [_started]}

    assert {:ok, result} = IncomingLegActivation.submit(prepared)
    assert result.submission.status == :accepted
    assert result.binding == prepared.binding
    assert result.service == configured
    assert result.media_url == prepared.media_url
    assert_receive {:test_telephony_answer, request}
    assert request == prepared.request
    refute_received {:test_usage_observations, [%{outcome: :in_progress}]}
  end

  test "rejected submission returns retained cleanup context and revokes its media token",
       context do
    assert {:ok, prepared} =
             IncomingLegActivation.prepare(
               service("reject"),
               context.claim,
               "rinc_rejected",
               context.leg,
               media_admission: context.admission,
               leg_id: fn -> "tleg-rejected" end,
               usage_reporter: {Vxpipe.Gateway.TestUsageReporter, self()}
             )

    assert {:error, :command_rejected, retained} = IncomingLegActivation.submit(prepared)
    assert retained.binding == prepared.binding
    assert retained.service == prepared.service
    assert retained.media_url == prepared.media_url
    assert retained.request == prepared.request
    assert retained.media_admission == context.admission
    assert retained.usage != prepared.usage
    assert_receive {:test_usage_observations, [%{outcome: :in_progress}]}
    assert_receive {:test_usage_observations, [%{outcome: :failed}]}
    token = media_token(retained.media_url)

    assert {:error, :invalid_media_token} =
             MediaAdmission.consume(context.admission, "ingress_telnyx_primary", token)
  end

  test "unknown answer submission keeps the original leg and usable media admission", context do
    assert {:ok, prepared} =
             IncomingLegActivation.prepare(
               service("unknown"),
               context.claim,
               "rinc_unknown",
               context.leg,
               media_admission: context.admission,
               leg_id: fn -> "tleg-unknown" end
             )

    assert {:ok, result} = IncomingLegActivation.submit(prepared)
    assert result.submission.status == :unknown
    assert result.binding == prepared.binding
    assert result.binding.provider_call_control_id == context.claim.provider_call_control_id
    assert result.service == prepared.service
    assert result.usage == prepared.usage

    assert {:ok, binding} =
             MediaAdmission.consume(
               context.admission,
               "ingress_telnyx_primary",
               media_token(result.media_url)
             )

    assert binding == prepared.binding
  end

  test "answers through the pinned service with one exact media admission", context do
    assert {:ok,
            %IncomingLegActivationResult{
              binding: binding,
              media_url: media_url,
              submission: submission,
              usage: usage
            }} =
             IncomingLegActivation.activate(
               service("accept"),
               context.claim,
               "rinc_phone-1",
               context.leg,
               media_admission: context.admission,
               leg_id: fn -> "tleg-incoming-1" end,
               usage_clock: fn -> ~U[2026-09-12 05:00:00.000Z] end,
               usage_reporter: {Vxpipe.Gateway.TestUsageReporter, self()}
             )

    assert submission.status == :accepted
    assert usage.attempt.attempt_id == "tleg-incoming-1"
    assert binding.client_state_leg_id == "tleg-incoming-1"
    assert binding.incarnation_id == "rinc_phone-1"

    assert_receive {:test_telephony_answer, request}
    assert_receive {:test_usage_observations, [started]}
    assert started.measurement.component == "carrier_legs"
    assert started.attribution.participant_id == context.claim.participant_id
    assert started.provider.operation_id == "call-leg-1"
    assert started.provider.session_id == "call-session-1"
    assert media_url == request.media_url
    assert request.leg.leg_id == "tleg-incoming-1"
    assert request.leg.provider_call_control_id == "call-control-1"

    assert %URI{scheme: "wss", host: "voice.example.test", path: path} =
             URI.parse(request.media_url)

    assert ["", "voice", "api", "telephony", "telnyx", "ingress_telnyx_primary", "media", token] =
             String.split(path, "/")

    assert {:ok, ^binding} =
             MediaAdmission.consume(context.admission, "ingress_telnyx_primary", token)
  end

  test "prepares synchronous Twilio media instructions without inventing a command call",
       context do
    claim = %{
      context.claim
      | provider: :twilio,
        provider_connection_id: "AC00000000000000000000000000000000",
        provider_call_control_id: "CA00000000000000000000000000000000",
        provider_call_leg_id: "CA00000000000000000000000000000000",
        provider_call_session_id: nil
    }

    assert {:ok,
            %IncomingLegActivationResult{
              binding: binding,
              media_url: media_url,
              submission: %{status: :accepted}
            }} =
             IncomingLegActivation.activate(
               twilio_service(),
               claim,
               "rinc_phone-2",
               context.leg,
               media_admission: context.admission,
               leg_id: fn -> "tleg-twilio-incoming-1" end
             )

    assert binding.provider == :twilio
    assert binding.provider_call_session_id == nil

    assert %URI{scheme: "wss", host: "voice.example.test", path: path} = URI.parse(media_url)

    assert ["", "voice", "api", "telephony", "twilio", "ingress_twilio_primary", "media", token] =
             String.split(path, "/")

    assert {:ok, ^binding} =
             MediaAdmission.consume(
               context.admission,
               "ingress_twilio_primary",
               token,
               twilio_service()
             )
  end

  test "revokes media admission when the carrier rejects the answer", context do
    assert {:error, :command_rejected} =
             IncomingLegActivation.activate(
               service("reject"),
               context.claim,
               "rinc_phone-1",
               context.leg,
               media_admission: context.admission,
               leg_id: fn -> "tleg-incoming-2" end,
               usage_clock: fn -> ~U[2026-09-12 05:30:00.000Z] end,
               usage_reporter: {Vxpipe.Gateway.TestUsageReporter, self()}
             )

    assert_receive {:test_telephony_answer, request}
    assert_receive {:test_usage_observations, [started]}
    assert_receive {:test_usage_observations, [failed]}
    assert started.outcome == :in_progress
    assert failed.outcome == :failed
    assert failed.measurement == nil

    token =
      request.media_url |> URI.parse() |> Map.fetch!(:path) |> String.split("/") |> List.last()

    assert {:error, :invalid_media_token} =
             MediaAdmission.consume(context.admission, "ingress_telnyx_primary", token)
  end

  defp media_token(url),
    do: url |> URI.parse() |> Map.fetch!(:path) |> String.split("/") |> List.last()

  defp service(api_key) do
    assert {:ok, service} =
             ConfiguredService.new(
               id: "primary-phone",
               ingress_key: "ingress_telnyx_primary",
               scope: {:tenant, "AAAAAAAAAAAAAAAA"},
               provider: :telnyx,
               provider_connection_id: "voice-application-1",
               public_key: Base.encode64(:binary.copy(<<1>>, 32)),
               api_key: api_key,
               public_base_url: "https://voice.example.test/voice",
               adapter: Vxpipe.Gateway.TestTelephonyAdapter
             )

    service
  end

  defp twilio_service do
    assert {:ok, service} =
             ConfiguredService.new(
               id: "primary-phone",
               ingress_key: "ingress_twilio_primary",
               scope: {:tenant, "AAAAAAAAAAAAAAAA"},
               provider: :twilio,
               account_sid: "AC00000000000000000000000000000000",
               auth_token: "twilio-test-auth-token",
               public_base_url: "https://voice.example.test/voice"
             )

    service
  end
end
