defmodule Vxpipe.Console.Integration.STSTransferConfiguredRoomTest do
  use ExUnit.Case, async: false

  alias Vxpipe.{CallEngine, Calls}

  alias Vxpipe.CallEngine.{
    RoomCapabilitySupervisor,
    TestAudioOutputSink,
    TestCallStartup,
    TestTransferConnection
  }

  alias Vxpipe.CallEngine.Capability.SpeechToSpeech
  alias Vxpipe.CallEngine.Command.AttachConnection

  alias Vxpipe.CallEngine.Event.{
    AgentSpeechStarted,
    AgentTurnCompleted,
    ParticipantTranscription,
    TextOutput,
    ToolCallCompleted,
    ToolCallStarted
  }

  alias Vxpipe.CallEngine.Media.{AudioFrame, PCMResampler}
  alias Vxpipe.Calls.{Administration, ProviderCredentials, ProviderCredentialSource}

  alias Vxpipe.Persistence.{
    AccessKeyStore,
    CallSpecStore,
    CallStore,
    CredentialKeyring,
    CredentialStore,
    ProviderCredentialStore,
    Repo
  }

  alias Vxpipe.Providers.Deepgram.LiveFixture
  alias Vxpipe.Providers.ElevenLabs.RealtimeSession
  alias Vxpipe.Providers.Google.STSSession
  alias Vxpipe.Providers.LiveModels

  @moduletag :live_providers
  @moduletag :live_gemini_elevenlabs_transfer
  @moduletag :capture_log
  @moduletag timeout: 90_000
  @sales_opening "Thanks for calling Northfield Garden Supply. What can I help you find today?"

  setup do
    if is_nil(Process.whereis(Repo)), do: start_supervised!(Repo)
    owner = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: true)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(owner) end)
    {:ok, keyring} = CredentialKeyring.new("test", %{"test" => :crypto.strong_rand_bytes(32)})

    options = [
      access_key_repository: {AccessKeyStore, Repo},
      credential_repository: {CredentialStore, Repo},
      call_spec_repository: {CallSpecStore, Repo},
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
    assert_receive {:test_call_ready, ^room_id}, 20_000

    assert {:ok, %{format: %{sample_rate: 16_000}}} =
             CallEngine.speech_to_speech_input_configuration(attachment)

    gemini = RoomCapabilitySupervisor.whereis_speech_to_speech(room.incarnation_id, source)
    monitor = Process.monitor(gemini)
    assert :ok = SpeechToSpeech.push_text(gemini, "Please transfer me to sales now.")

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

    # This checked-in recording says "The final word is telescope."
    {utterance, 0} = PCMResampler.resample(File.read!(LiveFixture.pcm_path()), 0, 16_000, 24_000)
    stream_utterance(command, attachment, utterance, 0)

    {reply, reply_ms} = receive_turn(sink, sales, command.connection_id)
    refute reply == opening
    caller_id = caller.participant_id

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
      "Hosted Gemini → ElevenLabs Realtime Mini transfer: caller received #{greeting_ms} ms of fixed greeting and #{reply_ms} ms of reply (#{retries} rejected opening renditions)."
    )
  end

  def provider_failure(
        [:vxpipe, :elevenlabs, :realtime, :opening_retry],
        _measurements,
        _metadata,
        observer
      ),
      do: send(observer, :opening_retried)

  def provider_failure(_event, _measurements, %{reason: reason}, observer),
    do: send(observer, {:elevenlabs_failure, reason})

  defp receive_turn(sink, sales, connection) do
    assert_receive {:vxpipe_event,
                    %AgentSpeechStarted{
                      participant_id: ^sales,
                      connection_id: ^connection,
                      correlation_id: response
                    }},
                   15_000

    {turn, first} =
      receive do
        {:test_audio_output, ^sink,
         %{
           participant_id: ^sales,
           connection_id: ^connection,
           audio_scope: :conversation,
           correlation_id: turn,
           sample_rate: 48_000,
           payload: first
         }} ->
          {turn, first}

        {:elevenlabs_failure, reason} ->
          flunk("Realtime Mini failed before destination playback: #{inspect(reason)}")
      after
        10_000 -> flunk("No destination audio reached the caller.")
      end

    audio =
      collect_reply(sink, sales, turn, [first], System.monotonic_time(:millisecond) + 20_000)

    duration_ms = div(byte_size(audio), 96)

    loud_samples =
      for <<sample::little-signed-16 <- audio>>, abs(sample) > 327, reduce: 0 do
        count -> count + 1
      end

    assert duration_ms >= 100
    assert loud_samples >= 480, "destination reply contained less than 10 ms above -40 dBFS"
    assert :ok = TestAudioOutputSink.settle_playback(sink, turn, duration_ms)

    assert_receive {:vxpipe_event,
                    %AgentTurnCompleted{participant_id: ^sales, correlation_id: ^response}},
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

    assert {:ok, draft} = Calls.save_call_spec(tenant.key, source(), options)
    assert draft.validation_errors == []

    assert {:ok, %{routes: [route]}} =
             Calls.publish_call_spec(tenant.key, draft.call_spec_id, draft.revision, options)

    assert {:ok, prepared, _token} = Calls.prepare_call(principal, route.key, %{}, options)

    runtime = [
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
      schema_version: "20260915.01",
      name: "Gemini to ElevenLabs sales transfer",
      entry_caller: "caller",
      entry_receiver: "receptionist",
      wait_sounds: nil,
      defaults: %{capabilities: %{}},
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "receptionist" =>
          agent(
            "google",
            LiveModels.speech("google", :sts),
            "When the caller asks for sales, invoke transfer immediately with destination sales. Do not speak before transferring.",
            ["sales"]
          ),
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

  defp agent(provider, model, prompt, transfers, first_message \\ %{mode: "wait_for_input"}) do
    %{
      type: "agent",
      prompt: prompt,
      first_message: first_message,
      tools: %{},
      transfers: transfers,
      capabilities: %{
        speech_to_speech: %{provider: provider, model: model, credential_name: "voice"}
      }
    }
  end

  defp stream_utterance(_command, _attachment, <<>>, _offset), do: :ok

  defp stream_utterance(command, attachment, pcm, offset) do
    size = min(byte_size(pcm), 960)
    <<chunk::binary-size(size), rest::binary>> = pcm

    frame = %AudioFrame{
      tenant_id: command.tenant_id,
      room_id: command.room_id,
      incarnation_id: command.incarnation_id,
      participant_id: command.participant_id,
      connection_id: command.connection_id,
      track_id: "microphone",
      codec: :linear16,
      sample_rate: 24_000,
      channels: 1,
      sequence_number: div(offset, 960),
      timestamp: div(offset, 2),
      payload: chunk,
      received_at: System.monotonic_time(:millisecond)
    }

    assert :ok =
             TestTransferConnection.run(command, fn ->
               CallEngine.push_speech_to_speech_audio(attachment, frame)
             end)

    # Pace the captured microphone samples at their native rate.
    reference = make_ref()
    Process.send_after(self(), {:microphone_tick, reference}, div(size, 48))
    assert_receive {:microphone_tick, ^reference}, 1_000
    stream_utterance(command, attachment, rest, offset + size)
  end

  defp collect_reply(sink, sales, turn, chunks, deadline) do
    receive do
      {:test_audio_output, ^sink,
       %{participant_id: ^sales, correlation_id: ^turn, payload: chunk}} ->
        collect_reply(sink, sales, turn, [chunk | chunks], deadline)

      {:elevenlabs_failure, reason} ->
        flunk("Realtime Mini failed during destination playback: #{inspect(reason)}")

      {:test_audio_output_interrupt, ^sink, ^turn, _played} ->
        flunk("Destination playback was interrupted.")

      {:test_audio_output_finish, ^sink, ^turn} ->
        chunks |> Enum.reverse() |> IO.iodata_to_binary()
    after
      max(deadline - System.monotonic_time(:millisecond), 0) ->
        flunk("destination reply did not finish")
    end
  end
end
