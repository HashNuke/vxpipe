defmodule Vxpipe.Console.Integration.STSTransferConfiguredRoomTest do
  use ExUnit.Case, async: false

  alias Vxpipe.{CallEngine, Calls}

  alias Vxpipe.CallEngine.{
    ParticipantCapabilitySupervisor,
    TestAudioOutputSink,
    TestCallStartup,
    TestTransferConnection
  }

  alias Vxpipe.CallEngine.Command.AttachConnection

  alias Vxpipe.CallEngine.Event.{
    AgentSpeechStarted,
    AgentTurnCompleted,
    ParticipantTranscription,
    TextOutput,
    ToolCallCompleted,
    ToolCallStarted
  }

  alias Vxpipe.Calls.{Administration, ProviderCredentials, ProviderCredentialSource}
  alias Vxpipe.Console.Test.STSTransferMicrophone

  alias Vxpipe.Persistence.{
    AccessKeyStore,
    FlowStore,
    CallStore,
    CredentialKeyring,
    CredentialStore,
    ProviderCredentialStore,
    Repo
  }

  alias Vxpipe.Providers.Deepgram.LiveFixture
  alias Vxpipe.Providers.ElevenLabs.{RealtimeSession, STTSession}
  alias Vxpipe.Providers.Google.STSSession
  alias Vxpipe.Providers.LiveModels

  @moduletag :live_providers
  @moduletag :live_gemini_elevenlabs_transfer
  @moduletag :capture_log
  @moduletag timeout: 155_000
  @minimum_source_ms 32_000
  # Generated offline with Flite (slt voice), mono signed 16-bit PCM at 16 kHz.
  @sales_request Path.expand("../fixtures/sts_transfer/request_sales_16k.s16le.gz", __DIR__)
  @sales_opening "Thanks for calling Northfield Garden Supply. What can I help you find today?"

  setup do
    if is_nil(Process.whereis(Repo)), do: start_supervised!(Repo)
    owner = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: true)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(owner) end)
    {:ok, keyring} = CredentialKeyring.new("test", %{"test" => :crypto.strong_rand_bytes(32)})

    options = [
      access_key_repository: {AccessKeyStore, Repo},
      credential_repository: {CredentialStore, Repo},
      flow_repository: {FlowStore, Repo},
      call_repository: {CallStore, Repo},
      provider_credential_repository: {ProviderCredentialStore, [repo: Repo, keyring: keyring]},
      registries: %{host_tools: %{}},
      publication_enabled: false
    ]

    %{options: Keyword.put(options, :credential_source, {ProviderCredentialSource, options})}
  end

  test "Gemini transfers the same caller to Realtime Mini and the caller receives its spoken reply",
       %{options: options} do
    handler = {__MODULE__, make_ref()}

    :ok =
      :telemetry.attach_many(
        handler,
        [
          [:vxpipe, :elevenlabs, :realtime, :failure],
          [:vxpipe, :providers, :google, :sts, :failure],
          [:vxpipe, :elevenlabs, :realtime, :opening_retry]
        ],
        &__MODULE__.provider_failure/4,
        self()
      )

    on_exit(fn -> :telemetry.detach(handler) end)
    {plan, room} = published_room(options)
    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    source = Map.fetch!(plan.participants, plan.entry_receiver).participant_id
    sales = Map.fetch!(plan.participants, "sales").participant_id
    room_id = plan.room_id

    identity = [
      tenant_id: plan.tenant_id,
      actor_id: plan.actor_id,
      room_id: room_id,
      incarnation_id: room.incarnation_id,
      participant_id: caller.participant_id,
      connection_id: "hosted-transfer-caller"
    ]

    assert {:ok, command} =
             AttachConnection.new(
               identity ++ [deadline: DateTime.add(DateTime.utc_now(), 20, :second)]
             )

    track = %{track_id: "microphone", codec: :linear16, sample_rate: 16_000, channels: 1}
    assert {:ok, attachment} = TestTransferConnection.attach(command, sink, input_track: track)
    attached_at = System.monotonic_time(:millisecond)
    {_welcome, _opening_duration} = receive_turn(sink, source, command.connection_id)
    assert_receive {:test_call_ready, ^room_id}, 20_000

    assert {:ok, %{format: %{sample_rate: 16_000}}} =
             CallEngine.speech_to_speech_input_configuration(attachment)

    gemini =
      ParticipantCapabilitySupervisor.whereis_speech_to_speech(
        room.tenant_id,
        room.room_id,
        source
      )

    monitor = Process.monitor(gemini)

    microphone =
      start_supervised!(
        {STSTransferMicrophone, {command, TestTransferConnection.attachment(command)}}
      )

    # Keep sending microphone frames past the observed 28-second disconnect before intake.
    reference = make_ref()
    remaining = max(attached_at + @minimum_source_ms - System.monotonic_time(:millisecond), 0)
    Process.send_after(self(), {:start_intake, reference}, remaining)
    assert_receive {:start_intake, ^reference}, @minimum_source_ms + 1_000

    product = File.read!(LiveFixture.pcm_path())
    assert :ok = STSTransferMicrophone.speak(microphone, product)

    for name <- ["read_variables", "update_variables"] do
      assert_receive {:vxpipe_event,
                      %ToolCallStarted{
                        name: ^name,
                        participant_id: ^source,
                        tool_call_id: variable_id
                      }},
                     20_000

      assert_receive {:vxpipe_event, %ToolCallCompleted{name: ^name, tool_call_id: ^variable_id}},
                     10_000
    end

    {_intake, _duration} = receive_turn(sink, source, command.connection_id)
    request = @sales_request |> File.read!() |> :zlib.gunzip()
    # The QA caller started speaking 2.38 seconds after the source finished its turn.
    assert :ok = STSTransferMicrophone.speak(microphone, request, 2_380)
    caller_id = caller.participant_id

    assert_receive {:vxpipe_event,
                    %ParticipantTranscription{
                      participant_id: ^caller_id,
                      final: true,
                      text: heard_intake
                    }},
                   15_000

    assert String.downcase(heard_intake) =~ "telescope"

    assert_receive {:vxpipe_event,
                    %ParticipantTranscription{
                      participant_id: ^caller_id,
                      final: true,
                      text: heard_request
                    }},
                   15_000

    assert String.downcase(heard_request) =~ "sales"

    IO.puts(
      "Hosted Gemini with Scribe: completed read_variables and update_variables, acknowledged intake and transcribed the spoken sales request."
    )

    assert_receive {:vxpipe_event,
                    %ToolCallStarted{
                      name: "transfer",
                      participant_id: ^source,
                      arguments: %{"destination" => "sales"},
                      tool_call_id: id
                    }},
                   15_000

    assert_receive {:vxpipe_event,
                    %ToolCallCompleted{
                      tool_call_id: ^id,
                      result: %{"destination" => "sales", "status" => "completed"}
                    }},
                   20_000

    transfer_ms = System.monotonic_time(:millisecond) - attached_at
    assert transfer_ms >= @minimum_source_ms
    assert_receive {:DOWN, ^monitor, :process, ^gemini, _reason}, 5_000

    assert {:ok, %{format: %{sample_rate: 24_000}}} =
             CallEngine.speech_to_speech_input_configuration(attachment)

    {opening, greeting_ms} = receive_turn(sink, sales, command.connection_id)

    assert_receive {:vxpipe_event,
                    %TextOutput{
                      participant_id: ^sales,
                      correlation_id: ^opening,
                      text: @sales_opening
                    }},
                   5_000

    assert :ok = STSTransferMicrophone.speak(microphone, product)

    {reply, reply_ms} = receive_turn(sink, sales, command.connection_id)
    refute reply == opening

    assert_receive {:vxpipe_event,
                    %ParticipantTranscription{
                      participant_id: ^caller_id,
                      final: true,
                      text: heard
                    }},
                   5_000

    assert String.downcase(heard) =~ "telescope"

    assert_receive {:vxpipe_event,
                    %TextOutput{participant_id: ^sales, correlation_id: ^reply, text: answer}},
                   5_000

    assert String.downcase(answer) =~ "telescope"

    retries =
      receive do
        :opening_retried -> 1
      after
        0 -> 0
      end

    IO.puts(
      "Hosted Gemini → ElevenLabs Realtime Mini transfer completed #{transfer_ms} ms after attachment: caller received #{greeting_ms} ms of fixed greeting and #{reply_ms} ms of reply (#{retries} rejected opening renditions)."
    )
  end

  def provider_failure(
        [:vxpipe, :elevenlabs, :realtime, :opening_retry],
        _measurements,
        _metadata,
        observer
      ),
      do: send(observer, :opening_retried)

  def provider_failure(
        [:vxpipe, :providers, :google, :sts, :failure],
        _measurements,
        %{stage: stage, reason: reason},
        observer
      ),
      do: send(observer, {:gemini_failure, stage, reason})

  def provider_failure(_event, _measurements, %{reason: reason}, observer),
    do: send(observer, {:elevenlabs_failure, reason})

  defp receive_turn(sink, agent, connection) do
    assert_receive {:vxpipe_event,
                    %AgentSpeechStarted{
                      participant_id: ^agent,
                      connection_id: ^connection,
                      correlation_id: response
                    }},
                   15_000

    {turn, first} =
      receive do
        {:test_audio_output, ^sink,
         %{
           participant_id: ^agent,
           connection_id: ^connection,
           audio_scope: :conversation,
           correlation_id: turn,
           sample_rate: 48_000,
           payload: first
         }} ->
          {turn, first}

        {:elevenlabs_failure, reason} ->
          flunk("Realtime Mini failed before agent playback: #{inspect(reason)}")

        {:gemini_failure, stage, reason} ->
          flunk("Gemini failed before agent playback at #{stage}: #{inspect(reason)}")
      after
        10_000 -> flunk("No agent audio reached the caller.")
      end

    audio =
      collect_reply(sink, agent, turn, [first], System.monotonic_time(:millisecond) + 20_000)

    duration_ms = div(byte_size(audio), 96)

    loud_samples =
      for <<sample::little-signed-16 <- audio>>, abs(sample) > 327, reduce: 0 do
        count -> count + 1
      end

    assert duration_ms >= 100
    assert loud_samples >= 480, "destination reply contained less than 10 ms above -40 dBFS"
    assert :ok = TestAudioOutputSink.settle_playback(sink, turn, duration_ms)

    assert_receive {:vxpipe_event,
                    %AgentTurnCompleted{participant_id: ^agent, correlation_id: ^response}},
                   5_000

    {response, duration_ms}
  end

  defp published_room(options) do
    {:ok, tenant, issued} =
      Administration.bootstrap_tenant("Hosted transfer", [:admin, :calls], options)

    {:ok, principal} = Administration.authenticate(tenant.key, issued.secret, :calls, options)

    for {provider, env} <- [{"google", "GEMINI_API_KEY"}, {"elevenlabs", "ELEVENLABS_API_KEY"}] do
      {:ok, _credential} =
        ProviderCredentials.provision(
          tenant.key,
          provider,
          "voice",
          "api_key",
          %{"api_key" => System.fetch_env!(env)},
          options
        )
    end

    assert {:ok, draft} = Calls.save_flow(tenant.key, source(), options)
    assert draft.validation_errors == []

    assert {:ok, %{routes: [route]}} =
             Calls.publish_flow(tenant.key, draft.flow_id, draft.revision, options)

    assert {:ok, prepared, _token} = Calls.prepare_call(principal, route.key, %{}, options)

    runtime = [
      speech_to_text: [
        providers: %{
          STTSession => [
            enabled: true,
            media_ingress: [
              maximum_frames: 50,
              maximum_bytes: 262_144,
              maximum_age_ms: 2_000,
              maximum_consecutive_overflows: 5
            ]
          ]
        }
      ],
      speech_to_speech: [
        providers: %{STSSession => [enabled: true], RealtimeSession => [enabled: true]}
      ]
    ]

    assert {:ok, room} =
             TestCallStartup.start_call(prepared.plan,
               speech_runtime: runtime,
               credential_source: {ProviderCredentialSource, options}
             )

    {prepared.plan, room}
  end

  defp source do
    %{
      schema_version: Vxpipe.CallEngine.FlowDefinition.schema_version(),
      name: "Gemini to ElevenLabs sales transfer",
      incoming_call: %{caller: "caller", handled_by: "receptionist"},
      wait_sounds: nil,
      defaults: %{
        model_type: "speech_to_speech",
        capabilities: %{
          speech_to_text: %{
            provider: "elevenlabs",
            model: LiveModels.speech("elevenlabs", :stt),
            vad: true,
            credential_name: "voice",
            options: %{language_code: "en"}
          }
        }
      },
      call_variables: %{
        sections: %{
          "intake" => %{
            schema: %{
              "type" => "object",
              "properties" => %{
                "product" => %{"type" => "string"},
                "stage" => %{"type" => "string"}
              },
              "additionalProperties" => false
            }
          }
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "receptionist" =>
          agent(
            "google",
            LiveModels.speech("google", :sts),
            "When the caller tells you their final word, first use read_variables to look up the intake section. Then use update_variables to save that word as product and received as stage. After both tools complete say Recorded and wait. When the caller asks for sales, invoke transfer immediately with destination sales before speaking.",
            ["sales"],
            %{mode: "fixed", text: "Welcome. How can I help you today?"}
          )
          |> put_in([:capabilities, :speech_to_speech, :options], %{voice: "Kore"})
          |> Map.put(:variable_permissions, %{"intake" => ["read", "write"]}),
        "sales" =>
          agent(
            "elevenlabs",
            "eleven_realtime_v1_mini",
            "You work in sales. When a caller names a product, repeat its name and offer to check stock. Keep your spoken response brief.",
            [],
            %{mode: "fixed", text: @sales_opening}
          )
      }
    }
  end

  defp agent(provider, model, prompt, transfers, first_message) do
    %{
      type: "agent",
      model_type: "speech_to_speech",
      prompt: prompt,
      first_message: first_message,
      tools: %{},
      transfers: transfers,
      capabilities: %{
        speech_to_speech: %{provider: provider, model: model, credential_name: "voice"}
      }
    }
  end

  defp collect_reply(sink, agent, turn, chunks, deadline) do
    receive do
      {:test_audio_output, ^sink,
       %{participant_id: ^agent, correlation_id: ^turn, payload: chunk}} ->
        collect_reply(sink, agent, turn, [chunk | chunks], deadline)

      {:elevenlabs_failure, reason} ->
        flunk("Realtime Mini failed during agent playback: #{inspect(reason)}")

      {:gemini_failure, stage, reason} ->
        flunk("Gemini failed during agent playback at #{stage}: #{inspect(reason)}")

      {:test_audio_output_interrupt, ^sink, ^turn, _played} ->
        flunk("Agent playback was interrupted.")

      {:test_audio_output_finish, ^sink, ^turn} ->
        chunks |> Enum.reverse() |> IO.iodata_to_binary()
    after
      max(deadline - System.monotonic_time(:millisecond), 0) ->
        flunk("agent reply did not finish")
    end
  end
end
