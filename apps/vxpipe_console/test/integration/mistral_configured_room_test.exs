defmodule Vxpipe.Console.Integration.MistralConfiguredRoomTest do
  use ExUnit.Case, async: false
  @moduletag :capture_log
  @moduletag timeout: 60_000

  alias Vxpipe.CallEngine
  alias Vxpipe.CallEngine.{CallInvocation, FlowDefinition, FlowDefinitionCompiler}
  alias Vxpipe.CallEngine.Command.AttachConnection
  alias Vxpipe.CallEngine.Event.ParticipantTranscription
  alias Vxpipe.CallEngine.Media.AudioFrame
  alias Vxpipe.CallEngine.RecognitionFixture
  alias Vxpipe.Calls.{Administration, ProviderCredentials, ProviderCredentialSource}
  alias Vxpipe.Console.Test.{PCMOutput, SpeechConnection}

  alias Vxpipe.Persistence.{
    FlowStore,
    CredentialKeyring,
    CredentialStore,
    ProviderCredentialStore,
    Repo
  }

  setup do
    if Process.whereis(Repo) == nil, do: start_supervised!(Repo)
    owner = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: true)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(owner) end)
    {:ok, keyring} = CredentialKeyring.new("test", %{"test" => :crypto.strong_rand_bytes(32)})

    %{
      options: [
        credential_repository: {CredentialStore, Repo},
        provider_credential_repository: {ProviderCredentialStore, [repo: Repo, keyring: keyring]},
        flow_repository: {FlowStore, Repo}
      ]
    }
  end

  test "saved service compiles chat, speech and the selected opening voice", %{options: options} do
    {plan, settings} = publish(options, "synthetic-private-marker")

    runtime =
      Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)
      |> Keyword.fetch!(:agent_runtime)

    settings = Keyword.merge(settings, agent_runtime: runtime, owner: self())
    assert {:ok, startup} = Vxpipe.CallEngine.PlanStartup.new(plan, settings)
    assert startup.text_to_speech.usage_provider.name == "mistral"
    assert startup.text_to_speech.provider_private[:config].voice == "voice_447"
    model = Keyword.fetch!(startup.agent_activation, :model)
    assert model.model.id == "mistral-small-latest"
    assert model.api_key == "synthetic-private-marker"

    assert Enum.any?(startup.speech_to_text_runtimes, fn {_id, runtime} ->
             runtime && runtime.usage_provider.name == "mistral" &&
               runtime.provider_private[:recognizer_private][:config].language == "en"
           end)

    refute inspect(startup) =~ "synthetic-private-marker"

    {:ok, own} =
      ProviderCredentials.provision(
        plan.tenant_id,
        "mistral",
        "voice",
        "api_key",
        %{"api_key" => "replacement-marker"},
        options
      )

    assert {:ok, rotated} = Vxpipe.CallEngine.PlanStartup.new(plan, settings)
    assert rotated.text_to_speech.provider_private[:config].api_key == "replacement-marker"

    refute rotated.text_to_speech.asset_cache_identity ==
             startup.text_to_speech.asset_cache_identity

    assert :ok = ProviderCredentials.delete(plan.tenant_id, own.id, options)
    assert {:ok, restored} = Vxpipe.CallEngine.PlanStartup.new(plan, settings)

    assert restored.text_to_speech.asset_cache_identity ==
             startup.text_to_speech.asset_cache_identity
  end

  @tag :live_providers
  @tag :live_mistral
  test "configured Mistral room plays its opening, listens and speaks a reply", %{
    options: options
  } do
    {plan, settings} = publish(options, System.fetch_env!("MISTRAL_API_KEY"))
    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan, settings)
    sink = start_supervised!({PCMOutput, observer: self()})
    {connection, identity} = attach(plan, room, sink)
    {opening, _turn} = collect_audio(sink)
    assert byte_size(opening) > 0
    assert :ok = PCMOutput.complete(sink)
    assert_receive {:configured_speech_ready, ^connection}, 15_000
    pcm = RecognitionFixture.sentence_pcm() <> :binary.copy(<<0, 0>>, 16_000 * 4)
    stream_pcm(connection, identity, pcm, 0)
    assert_receive {:vxpipe_event, %ParticipantTranscription{final: true} = transcript}, 15_000
    assert RecognitionFixture.sentence_recognized?(transcript.text)
    {reply, reply_turn} = collect_audio(sink)
    assert byte_size(reply) > 0
    assert reply_turn == transcript.correlation_id
    assert :ok = PCMOutput.complete(sink)
  end

  defp publish(options, key) do
    assert {:ok, tenant, _} =
             Administration.bootstrap_tenant("Mistral configured room", [:admin], options)

    assert {:ok, _service} =
             ProviderCredentials.provision(
               :platform,
               "mistral",
               "voice",
               "api_key",
               %{"api_key" => key},
               options
             )

    assert {:ok, draft} = Vxpipe.Calls.save_flow(tenant.key, source(), options)
    assert draft.validation_errors == []

    assert {:ok, publication} =
             Vxpipe.Calls.publish_flow(
               tenant.key,
               draft.flow_id,
               draft.revision,
               options
             )

    private? = not String.contains?(:erlang.term_to_binary(publication), key)
    assert private?, "publication leaked credential"

    assert {:ok, spec} =
             FlowDefinition.new(publication.flow_definition,
               resource_id: publication.flow_id,
               revision: publication.revision
             )

    assert {:ok, invocation} =
             CallInvocation.new(
               %{
                 flow: %{id: publication.flow_id, revision: publication.revision},
                 transport: %{type: "web"}
               },
               tenant_id: tenant.key,
               actor_id: "mistral-room-test"
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(spec, invocation, %{host_tools: %{}})

    {plan, [credential_source: {ProviderCredentialSource, options}]}
  end

  defp source do
    voice = %{
      provider: "mistral",
      model: "voxtral-mini-tts-3-0",
      credential_name: "voice",
      options: %{voice: "voice_447"}
    }

    %{
      schema_version: Vxpipe.CallEngine.FlowDefinition.schema_version(),
      name: "Mistral configured room",
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      conversation_languages: ["en-US"],
      wait_sounds: nil,
      defaults: %{
        model_type: "llm",
        capabilities: %{
          model_inference: %{
            provider: "mistral",
            model: "mistral-small-latest",
            credential_name: "voice"
          },
          speech_to_text: %{
            provider: "mistral",
            model: "voxtral-mini-transcribe-realtime-3-0",
            credential_name: "voice"
          },
          text_to_speech: voice
        }
      },
      participants: %{
        "__entry__" => %{type: "entry", opening: %{type: "text", text: "Hello."}},
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "assistant" => %{
          type: "agent",
          prompt: "Answer briefly.",
          first_message: %{mode: "wait_for_input"},
          tools: %{},
          transfers: []
        }
      }
    }
  end

  defp attach(plan, room, sink) do
    participant = Map.fetch!(plan.participants, plan.entry_caller)

    identity = [
      tenant_id: plan.tenant_id,
      actor_id: plan.actor_id,
      room_id: plan.room_id,
      incarnation_id: room.incarnation_id,
      participant_id: participant.participant_id,
      connection_id: "mistral-room-caller"
    ]

    assert {:ok, command} =
             AttachConnection.new(
               identity ++ [deadline: DateTime.add(DateTime.utc_now(), 20, :second)]
             )

    connection =
      start_supervised!(
        {SpeechConnection, command: command, observer: self(), output: sink, audit_events?: true}
      )

    assert {:ok, attachment} = SpeechConnection.attach(connection)

    on_exit(fn ->
      try do
        GenServer.stop(attachment.room_authority, :shutdown)
      catch
        :exit, {:noproc, _call} -> :ok
      end
    end)

    {connection, identity}
  end

  defp collect_audio(sink),
    do: collect_audio(sink, [], nil, System.monotonic_time(:millisecond) + 15_000)

  defp collect_audio(sink, frames, turn, deadline) do
    remaining = deadline - System.monotonic_time(:millisecond)
    assert remaining > 0, "room audio exceeded its deadline"

    receive do
      {:configured_pcm, ^sink, frame} ->
        assert frame.codec == :linear16
        assert frame.sample_rate == 48_000
        assert frame.channels == 1
        assert turn == nil or turn == frame.correlation_id
        collect_audio(sink, [frame.payload | frames], frame.correlation_id, deadline)

      {:configured_pcm_finished, ^sink, finished} ->
        assert finished == turn
        {frames |> Enum.reverse() |> IO.iodata_to_binary(), finished}
    after
      remaining -> flunk("room audio did not finish")
    end
  end

  defp stream_pcm(_connection, _identity, "", position), do: position

  defp stream_pcm(connection, identity, pcm, position) do
    size = min(byte_size(pcm), 640)
    <<chunk::binary-size(^size), rest::binary>> = pcm

    frame =
      struct!(
        AudioFrame,
        Keyword.take(identity, [
          :tenant_id,
          :room_id,
          :incarnation_id,
          :participant_id,
          :connection_id
        ]) ++
          [
            track_id: "configured-speech",
            codec: :linear16,
            sample_rate: 16_000,
            channels: 1,
            sequence_number: div(position, 640),
            timestamp: div(position, 2),
            payload: chunk,
            received_at: System.monotonic_time(:millisecond)
          ]
      )

    assert :ok = CallEngine.push_audio(SpeechConnection.attachment(connection), frame)

    # Pace real media; this timer controls input rate, not test synchronization.
    token = make_ref()
    Process.send_after(self(), {:mistral_pcm_pace, token}, div(size, 32))
    assert_receive {:mistral_pcm_pace, ^token}, 2_000
    stream_pcm(connection, identity, rest, position + size)
  end
end
