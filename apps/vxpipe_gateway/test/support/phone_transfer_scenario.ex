defmodule Vxpipe.Gateway.PhoneTransferScenario do
  @moduledoc false

  alias Vxpipe.CallEngine.{
    FlowDefinition,
    CallInvocation,
    FlowDefinitionCompiler
  }

  import ExUnit.Assertions
  alias Vxpipe.CallEngine.Command.SendText
  alias Vxpipe.CallEngine.Telephony.Event

  alias Vxpipe.Gateway.Telephony.{
    LegSupervisor,
    MediaAdmission,
    MediaSupervisor,
    OutgoingLegConnector
  }

  @twilio_account_sid "AC00000000000000000000000000000000"
  @twilio_call_sid "CA00000000000000000000000000000001"
  @twilio_stream_sid "MZ00000000000000000000000000000001"

  def compile_plan(provider \\ :telnyx, overrides \\ []) do
    {:ok, flow} =
      FlowDefinition.new(
        %{
          schema_version: FlowDefinition.schema_version(),
          wait_sounds: %{call_setup: nil},
          incoming_call: %{caller: "caller", handled_by: "reception"},
          defaults: %{
            model_type: "llm",
            capabilities: %{speech_to_text: %{provider: "morse", model: "morse"}}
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
              transfers: ["human-support"]
            },
            "human-support" => %{
              type: "human",
              description: "A human support specialist",
              connection: %{
                service: "primary-phone",
                mode: "dial",
                caller_id: %{type: "number", number: "+15550001000"},
                number: "+15550001001"
              },
              capabilities: %{
                text_to_speech: %{
                  provider: "deepgram",
                  model: "flux-test-voice",
                  options: %{
                    encoding: "linear16",
                    sample_rate: 48_000
                  }
                }
              },
              transfer_notice: "This call is recorded."
            }
          },
          transfer_policy: %{attempt_timeout_ms: 10_000},
          limits: %{max_duration_ms: 60_000}
        },
        resource_id: "outbound-phone-transfer-flow",
        revision: 1
      )

    {:ok, invocation} =
      CallInvocation.new(
        %{
          flow: %{id: "outbound-phone-transfer-flow", revision: 1},
          initial_variables: %{},
          transport: %{type: "web"}
        },
        tenant_id: "outboundphoneten",
        actor_id: "actor-outbound-phone",
        call_id: unique_id("call"),
        room_id: unique_id("room")
      )

    {:ok, plan} =
      FlowDefinitionCompiler.compile(flow, invocation, %{
        host_tools: %{}
      })

    plan
    |> Vxpipe.Gateway.TestTelephonyServiceRepository.pin_plan(
      service(provider, plan.tenant_id, self(), overrides)
    )
  end

  def connector(provider, tenant_id, observer, leg_id, service_overrides \\ []) do
    registry =
      Vxpipe.Gateway.TestTelephonyServiceRepository.registry(
        enabled: true,
        services: [service(provider, tenant_id, observer, service_overrides)]
      )

    {OutgoingLegConnector,
     [
       leg_id: fn -> leg_id end,
       leg_supervisor: LegSupervisor,
       media_admission: MediaAdmission,
       media_supervisor: MediaSupervisor,
       service_registry: registry
     ]}
  end

  def attach_caller(plan, room, output_sink) do
    assert {:ok, attachment} =
             Vxpipe.CallEngine.TestCallStartup.attach_caller(plan, room, output_sink,
               connection_id: "caller-connection"
             )

    assert_receive {:test_tts_transport_started, source_tts, _connection}, 2_000

    Vxpipe.CallEngine.TestTextToSpeechTransport.deliver_control(
      source_tts,
      ~s({"type":"Connected","request_id":"source-ready"})
    )

    Vxpipe.CallEngine.TestCallStartup.await_ready(room.room_id, output_sink)
    {:ok, attachment}
  end

  def send_command(plan, room, caller, content) do
    {:ok, command} =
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

  def media_started_event(:telnyx, leg_id) do
    %Event{
      kind: :media_started,
      provider: :telnyx,
      provider_call_control_id: "outbound-call-control",
      provider_connection_id: "voice-application-1",
      provider_call_leg_id: "outbound-call-leg",
      provider_call_session_id: "outbound-call-session",
      leg_id: leg_id,
      stream_id: "outbound-stream"
    }
  end

  def media_started_event(:twilio, leg_id) do
    %Event{
      kind: :media_started,
      provider: :twilio,
      provider_call_control_id: @twilio_call_sid,
      provider_connection_id: @twilio_account_sid,
      provider_call_leg_id: @twilio_call_sid,
      provider_call_session_id: nil,
      leg_id: leg_id,
      stream_id: @twilio_stream_sid
    }
  end

  def dtmf_event(:telnyx, leg_id, digit) do
    %Event{
      kind: :dtmf,
      provider: :telnyx,
      provider_event_id: unique_id("event"),
      provider_call_control_id: "outbound-call-control",
      provider_connection_id: "voice-application-1",
      provider_call_leg_id: "outbound-call-leg",
      provider_call_session_id: "outbound-call-session",
      leg_id: leg_id,
      digit: digit,
      occurred_at: DateTime.utc_now()
    }
  end

  def dtmf_event(:twilio, leg_id, digit) do
    %Event{
      kind: :dtmf,
      provider: :twilio,
      provider_event_id: unique_id("event"),
      provider_call_control_id: @twilio_call_sid,
      provider_connection_id: @twilio_account_sid,
      provider_call_leg_id: @twilio_call_sid,
      provider_call_session_id: nil,
      leg_id: leg_id,
      digit: digit,
      occurred_at: DateTime.utc_now()
    }
  end

  def answering_machine_event(:telnyx) do
    %Event{
      kind: :answering_machine,
      provider: :telnyx,
      provider_event_id: unique_id("event"),
      provider_call_control_id: "outbound-call-control",
      provider_connection_id: "voice-application-1",
      provider_call_leg_id: "outbound-call-leg",
      provider_call_session_id: "outbound-call-session",
      answering_machine: :machine,
      occurred_at: DateTime.utc_now()
    }
  end

  def answering_machine_event(:twilio) do
    %Event{
      kind: :answering_machine,
      provider: :twilio,
      provider_event_id: unique_id("event"),
      provider_call_control_id: @twilio_call_sid,
      provider_connection_id: @twilio_account_sid,
      provider_call_leg_id: @twilio_call_sid,
      provider_call_session_id: nil,
      answering_machine: :machine,
      occurred_at: DateTime.utc_now()
    }
  end

  def finish_private_briefing(briefing_tts) do
    Vxpipe.CallEngine.TestTextToSpeechTransport.deliver_control(
      briefing_tts,
      ~s({"type":"SpeechStarted","request_id":"req","speech_id":"private-briefing"})
    )

    Vxpipe.CallEngine.TestTextToSpeechTransport.deliver_audio(
      briefing_tts,
      :binary.copy(<<1_000::little-signed-16>>, 960)
    )

    Vxpipe.CallEngine.TestTextToSpeechTransport.deliver_control(
      briefing_tts,
      ~s({"type":"SpeechMetadata","request_id":"req","speech_id":"private-briefing"})
    )
  end

  def unique_id(prefix) do
    "#{prefix}-#{System.unique_integer([:positive, :monotonic])}"
  end

  defp service(provider, tenant_id, observer, overrides)

  defp service(:telnyx, tenant_id, observer, overrides) do
    Keyword.merge(
      [
        id: "primary-phone",
        ingress_key: "outbound_ingress",
        scope: {:tenant, tenant_id},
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

  defp service(:twilio, tenant_id, observer, overrides) do
    Keyword.merge(
      [
        id: "primary-phone",
        ingress_key: "outbound_ingress",
        scope: {:tenant, tenant_id},
        provider: :twilio,
        account_sid: @twilio_account_sid,
        auth_token: "observer:#{:erlang.pid_to_list(observer)}",
        outbound_number: "+15550001000",
        public_base_url: "https://voice.example.test/voice",
        adapter: Vxpipe.Gateway.TestTwilioTelephonyAdapter
      ],
      overrides
    )
  end

  defp future_deadline, do: DateTime.add(DateTime.utc_now(), 5, :second)
end
