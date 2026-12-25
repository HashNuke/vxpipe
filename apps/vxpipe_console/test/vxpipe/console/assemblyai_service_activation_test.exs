defmodule Vxpipe.Console.AssemblyAIServiceActivationTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine.{CallInvocation, FlowDefinition, FlowDefinitionCompiler, PlanStartup}
  alias Vxpipe.Calls.{Administration, ProviderCredentials, ProviderCredentialSource}

  alias Vxpipe.Persistence.{
    CredentialKeyring,
    CredentialStore,
    FlowStore,
    ProviderCredentialStore,
    Repo
  }

  alias Vxpipe.Providers.AssemblyAI.TTSSession
  alias Vxpipe.Providers.AssemblyAI.STTSession
  alias Vxpipe.Providers.AssemblyAI.{STT, TTS}

  setup do
    if Process.whereis(Repo) == nil, do: start_supervised!(Repo)
    owner = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: true)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(owner) end)
    {:ok, keyring} = CredentialKeyring.new("test", %{"test" => :crypto.strong_rand_bytes(32)})

    options = [
      credential_repository: {CredentialStore, Repo},
      provider_credential_repository: {ProviderCredentialStore, [repo: Repo, keyring: keyring]},
      flow_repository: {FlowStore, Repo}
    ]

    %{options: options}
  end

  test "published AssemblyAI calls use a tenant override or the inherited platform key", %{
    options: options
  } do
    assert {:ok, tenant, _} =
             Administration.bootstrap_tenant("AssemblyAI service", [:admin], options)

    assert {:ok, platform} =
             ProviderCredentials.provision(
               :platform,
               "assemblyai",
               "voice",
               "api_key",
               %{"api_key" => "synthetic-platform-assemblyai"},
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
               actor_id: "operator-test"
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(spec, invocation, %{host_tools: %{}})

    runtime_options = [
      owner: self(),
      credential_source: {ProviderCredentialSource, options},
      agent_runtime:
        Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)
        |> Keyword.fetch!(:agent_runtime),
      text_to_speech: [providers: %{TTSSession => [enabled: true, maximum_requests: 4]}],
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
      ]
    ]

    assert {:ok, inherited} = PlanStartup.new(plan, runtime_options)

    assert Keyword.fetch!(inherited.text_to_speech.provider_private, :config).api_key ==
             "synthetic-platform-assemblyai"

    assert inherited.text_to_speech.asset_cache_identity["credential"]["id"] == platform.id
    assert Keyword.fetch!(inherited.text_to_speech.provider_private, :config).language == "es"
    assert stt_config(inherited).api_key == "synthetic-platform-assemblyai"

    assert URI.parse(STT.connection_options(stt_config(inherited)).url).host ==
             "streaming.us.assemblyai.com"

    assert URI.parse(TTS.connection_options(tts_config(inherited)).url).host ==
             "tts.us.assemblyai.com"

    assert {:ok, own} =
             ProviderCredentials.provision(
               tenant.key,
               "assemblyai",
               "voice",
               "api_key",
               %{"api_key" => "synthetic-tenant-assemblyai", "region" => "eu"},
               options
             )

    assert {:ok, overridden} = PlanStartup.new(plan, runtime_options)

    assert Keyword.fetch!(overridden.text_to_speech.provider_private, :config).api_key ==
             "synthetic-tenant-assemblyai"

    refute overridden.text_to_speech.asset_cache_identity ==
             inherited.text_to_speech.asset_cache_identity

    refute inspect(overridden) =~ "synthetic-tenant-assemblyai"
    assert stt_config(overridden).api_key == "synthetic-tenant-assemblyai"

    assert URI.parse(STT.connection_options(stt_config(overridden)).url).host ==
             "streaming.eu.assemblyai.com"

    assert URI.parse(TTS.connection_options(tts_config(overridden)).url).host ==
             "tts.eu.assemblyai.com"

    refute :erlang.term_to_binary(publication) =~ "synthetic-"

    operator = %Vxpipe.Calls.InstallationOperator{grant: :installation_operator}

    assert {:ok, _rotated} =
             Vxpipe.Calls.update_operator_credential(
               operator,
               tenant.key,
               own.id,
               "assemblyai",
               "api_key",
               %{"api_key" => "synthetic-rotated-assemblyai"},
               options
             )

    assert {:ok, rotated} = PlanStartup.new(plan, runtime_options)
    assert stt_config(rotated).api_key == "synthetic-rotated-assemblyai"

    assert URI.parse(TTS.connection_options(tts_config(rotated)).url).host ==
             "tts.eu.assemblyai.com"

    assert {:ok, _updated} =
             Vxpipe.Calls.update_operator_credential(
               operator,
               tenant.key,
               own.id,
               "assemblyai",
               "api_key",
               %{"region" => "us"},
               options
             )

    assert {:ok, updated} = PlanStartup.new(plan, runtime_options)
    assert stt_config(updated).api_key == "synthetic-rotated-assemblyai"

    assert URI.parse(TTS.connection_options(tts_config(updated)).url).host ==
             "tts.us.assemblyai.com"

    assert :ok = ProviderCredentials.delete(tenant.key, own.id, options)
    assert {:ok, restored} = PlanStartup.new(plan, runtime_options)

    assert restored.text_to_speech.asset_cache_identity ==
             inherited.text_to_speech.asset_cache_identity

    assert stt_config(restored).api_key == "synthetic-platform-assemblyai"
  end

  defp tts_config(startup), do: Keyword.fetch!(startup.text_to_speech.provider_private, :config)

  defp stt_config(startup) do
    [runtime] = startup.speech_to_text_runtimes |> Map.values() |> Enum.reject(&is_nil/1)
    assert {Vxpipe.CallEngine.Speech.ConversationalSTT, composed} = runtime.provider
    assert Keyword.fetch!(composed, :vad) == false
    assert Keyword.fetch!(composed, :provider) == STTSession
    public = Keyword.fetch!(composed, :options)
    assert Keyword.fetch!(public, :model) == "assemblyai-stt-3-7-realtime-agent"
    assert Keyword.fetch!(public, :language_codes) == ~w(zh yue es en)
    assert runtime.usage_provider.name == "assemblyai"

    runtime.provider_private
    |> Keyword.fetch!(:recognizer_private)
    |> Keyword.fetch!(:config)
  end

  defp source do
    %{
      schema_version: Vxpipe.CallEngine.FlowDefinition.schema_version(),
      name: "AssemblyAI voice",
      conversation_languages: ~w(cmn-CN cmn-TW yue-Hant-HK es-MX en-US),
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      wait_sounds: nil,
      defaults: %{
        model_type: "llm",
        capabilities: %{
          model_inference: %{provider: "fixture", model: "echo"},
          speech_to_text: %{
            provider: "assemblyai",
            model: "assemblyai-stt-3-7-realtime-agent",
            credential_name: "voice"
          },
          text_to_speech: %{
            provider: "assemblyai",
            model: "assemblyai-tts-1",
            credential_name: "voice",
            options: %{voice: "aai-kyla"}
          }
        }
      },
      participants: %{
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
end
