defmodule Vxpipe.Gateway.TelephonyCallScenario do
  @moduledoc false

  alias Vxpipe.CallEngine.{FlowDefinition, CallInvocation, FlowDefinitionCompiler}
  alias Vxpipe.Calls.{PreparedCall, TelephonyAdmissionClaim}

  alias Vxpipe.Gateway.Telephony.{
    LegSupervisor,
    MediaSupervisor,
    OutgoingLegConnector
  }

  @twilio_account_sid "AC00000000000000000000000000000000"
  @twilio_inbound_call_sid "CA00000000000000000000000000000000"

  def build(
        provider,
        observer,
        credential,
        media_admission,
        inbound_leg_id,
        outbound_leg_id,
        options \\ []
      )
      when provider in [:telnyx, :twilio] and is_pid(observer) do
    plan = compile_plan(provider, options)
    service_options = service_options(provider, plan.tenant_id, credential, observer, options)

    plan = Vxpipe.Gateway.TestTelephonyServiceRepository.pin_plan(plan, service_options)

    caller = Map.fetch!(plan.participants, "caller")

    registry =
      Vxpipe.Gateway.TestTelephonyServiceRepository.registry(
        enabled: true,
        services: [service_options]
      )

    connector =
      {OutgoingLegConnector,
       [
         leg_id: fn -> outbound_leg_id end,
         leg_supervisor: LegSupervisor,
         media_admission: media_admission,
         media_supervisor: MediaSupervisor,
         service_registry: registry
       ]}

    runtime_options =
      [
        speech_runtime: Vxpipe.CallEngine.TestCallStartup.speech_runtime(),
        media_admission: media_admission,
        outbound_leg_connector: connector,
        service_registry: registry,
        telephony_leg_id: fn -> inbound_leg_id end,
        telephony_media_supervisor: MediaSupervisor
      ] ++ Keyword.take(options, [:recording])

    %{
      claim: claim(provider, plan, caller.participant_id),
      plan: plan,
      runtime_options: runtime_options,
      service_options: service_options
    }
  end

  defp compile_plan(provider, options) do
    id = System.unique_integer([:positive, :monotonic])

    caller_speech =
      case Keyword.get(options, :caller_stt, :default) do
        :pcmu ->
          speech_selection(:twilio)

        :scribe ->
          %{
            provider: "elevenlabs",
            model: "scribe_v2_realtime",
            vad: Keyword.get(options, :caller_vad, false)
          }
          |> Map.merge(Keyword.get(options, :recognition_options, %{}))

        :default ->
          speech_selection(provider)
      end

    {tools, host_tools} =
      if Keyword.get(options, :background_tool, false) do
        {%{
           "wait_for_test" => %{
             type: "host",
             tool: "wait_for_test",
             conversation_mode: "non_blocking"
           }
         }, %{"wait_for_test" => Vxpipe.CallEngine.TestBlockingTool}}
      else
        {%{}, %{}}
      end

    voice = %{
      provider: "deepgram",
      model: "flux-test-voice",
      options: %{encoding: "linear16", sample_rate: 48_000}
    }

    staff_capabilities =
      if Keyword.get(options, :support_speech_to_text?, false) do
        %{text_to_speech: voice, speech_to_text: speech_selection(provider)}
      else
        %{text_to_speech: voice}
      end

    {:ok, flow} =
      FlowDefinition.new(
        %{
          schema_version: FlowDefinition.schema_version(),
          incoming_call: %{caller: "caller", handled_by: "reception"},
          defaults: %{model_type: "llm", capabilities: %{speech_to_text: caller_speech}},
          media_policy: %{record_audio: Keyword.has_key?(options, :recording)},
          wait_sounds: Keyword.get(options, :wait_sounds, %{}),
          participants: %{
            "caller" => %{
              type: "human",
              connection:
                %{
                  service: "primary-phone",
                  mode: "receive",
                  admission: "start_call",
                  number: Keyword.get(options, :incoming_number, "+15550001000")
                }
                |> Map.merge(Keyword.get(options, :incoming_connection, %{}))
            },
            "reception" => %{
              type: "agent",
              prompt: "Route callers safely.",
              first_message: %{mode: "wait_for_input"},
              capabilities: %{
                model_inference: %{
                  provider: "fixture",
                  model: Keyword.get(options, :model, "test:scripted")
                },
                text_to_speech: voice
              },
              tools: Keyword.get(options, :tools, tools),
              transfers: ["human-support"]
            },
            "human-support" => %{
              type: "human",
              description: "A human support specialist",
              capabilities: staff_capabilities,
              connection: %{
                service: Keyword.get(options, :staff_service, "primary-phone"),
                mode: "dial",
                caller_id: Keyword.get(options, :staff_caller_id, %{type: "incoming_number"}),
                number: "+15550001002"
              },
              transfer_notice: "This call is recorded."
            }
          },
          transfer_policy: Keyword.get(options, :transfer_policy, %{attempt_timeout_ms: 10_000}),
          limits: %{max_duration_ms: 60_000}
        }
        |> Map.merge(Keyword.get(options, :call_settings, %{}))
        |> select_handler(options[:phone_only]),
        resource_id: "telephony-harness-flow",
        revision: 1
      )

    {:ok, invocation} =
      CallInvocation.new(
        %{
          flow: %{id: "telephony-harness-flow", revision: 1},
          initial_variables: %{},
          transport: %{type: "telephony"}
        },
        tenant_id: "th" <> String.pad_leading(Integer.to_string(id, 36), 14, "0"),
        actor_id: "actor-telephony-harness",
        call_id: "call-telephony-harness-#{id}",
        room_id: "room-telephony-harness-#{id}"
      )

    {:ok, plan} =
      FlowDefinitionCompiler.compile(flow, invocation, %{
        host_tools: host_tools
      })

    plan
  end

  defp select_handler(source, true) do
    %{
      source
      | incoming_call: %{caller: "caller", handled_by: "human-support", phone_handler: %{}},
        participants: Map.delete(source.participants, "reception"),
        defaults: %{model_type: "llm", capabilities: %{}}
    }
  end

  defp select_handler(source, _), do: source

  defp speech_selection(:telnyx),
    do: %{
      provider: "deepgram",
      model: "flux-general-multi",
      options: %{encoding: "opus", sample_rate: 16_000}
    }

  defp speech_selection(:twilio),
    do: %{
      provider: "deepgram",
      model: "flux-general-multi",
      options: %{encoding: "linear16", sample_rate: 8_000}
    }

  defp claim(provider, plan, participant_id) do
    identity = claim_identity(provider)

    call = %PreparedCall{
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
      state: :admitting,
      room_id: plan.room_id,
      created_at: ~U[2026-09-11 15:00:00Z],
      started_at: nil,
      ended_at: nil,
      incarnation_id: nil,
      terminal_reason: nil
    }

    struct!(
      TelephonyAdmissionClaim,
      Map.merge(identity, %{
        accepted_at: ~U[2026-09-11 15:00:00Z],
        call: call,
        participant_id: participant_id,
        participant_ref: "caller",
        service: "primary-phone",
        service_id: Map.fetch!(plan.participants, "caller").telephony_service.service_id
      })
    )
  end

  defp claim_identity(:telnyx) do
    %{
      provider: :telnyx,
      provider_event_id: "event-incoming-harness",
      provider_connection_id: "voice-application-harness",
      provider_call_control_id: "inbound-call-control",
      provider_call_leg_id: "inbound-call-leg",
      provider_call_session_id: "inbound-call-session"
    }
  end

  defp claim_identity(:twilio) do
    %{
      provider: :twilio,
      provider_event_id: "#{@twilio_inbound_call_sid}:incoming",
      provider_connection_id: @twilio_account_sid,
      provider_call_control_id: @twilio_inbound_call_sid,
      provider_call_leg_id: @twilio_inbound_call_sid,
      provider_call_session_id: nil
    }
  end

  defp service_options(:telnyx, tenant_id, public_key, observer, options) do
    [
      id: "primary-phone",
      ingress_key: tenant_id,
      scope: {:tenant, tenant_id},
      provider: :telnyx,
      provider_connection_id: "voice-application-harness",
      public_key: Base.encode64(public_key),
      api_key:
        "#{Keyword.get(options, :command_mode, "observer")}:#{:erlang.pid_to_list(observer)}",
      outbound_number: Keyword.get(options, :outbound_number, "+15550001000"),
      public_base_url: "https://voice.example.test",
      adapter: Vxpipe.Gateway.TestTelephonyAdapter
    ]
  end

  defp service_options(:twilio, tenant_id, auth_token, _observer, _options) do
    [
      id: "primary-phone",
      ingress_key: tenant_id,
      scope: {:tenant, tenant_id},
      provider: :twilio,
      account_sid: @twilio_account_sid,
      auth_token: auth_token,
      outbound_number: "+15550001000",
      public_base_url: "https://voice.example.test",
      adapter: Vxpipe.Gateway.TestTwilioTelephonyAdapter
    ]
  end
end
