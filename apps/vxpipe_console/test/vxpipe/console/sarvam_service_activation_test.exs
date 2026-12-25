defmodule Vxpipe.Console.SarvamServiceActivationTest do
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

  alias Vxpipe.Providers.Sarvam.TTSSession
  alias Vxpipe.Providers.Sarvam.STTSession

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

  test "published Sarvam calls use a tenant override or the inherited platform key", %{
    options: options
  } do
    assert {:ok, tenant, _} =
             Administration.bootstrap_tenant("Sarvam service", [:admin], options)

    assert {:ok, platform} =
             ProviderCredentials.provision(
               :platform,
               "sarvam",
               "voice",
               "api_key",
               %{"api_key" => "synthetic-platform-sarvam"},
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
             "synthetic-platform-sarvam"

    assert inherited.text_to_speech.asset_cache_identity["credential"]["id"] == platform.id
    assert Keyword.fetch!(inherited.text_to_speech.provider_private, :config).language == "hi-IN"
    assert stt_key(inherited) == "synthetic-platform-sarvam"

    assert {:ok, own} =
             ProviderCredentials.provision(
               tenant.key,
               "sarvam",
               "voice",
               "api_key",
               %{"api_key" => "synthetic-tenant-sarvam"},
               options
             )

    assert {:ok, overridden} = PlanStartup.new(plan, runtime_options)

    assert Keyword.fetch!(overridden.text_to_speech.provider_private, :config).api_key ==
             "synthetic-tenant-sarvam"

    refute overridden.text_to_speech.asset_cache_identity ==
             inherited.text_to_speech.asset_cache_identity

    refute inspect(overridden) =~ "synthetic-tenant-sarvam"
    assert stt_key(overridden) == "synthetic-tenant-sarvam"

    assert Keyword.fetch!(overridden.text_to_speech.provider_private, :config).voice ==
             "simran_en_customer"

    refute :erlang.term_to_binary(publication) =~ "synthetic-"

    assert {:ok, rotated} =
             ProviderCredentials.replace(
               tenant.key,
               own.id,
               "sarvam",
               "api_key",
               %{"api_key" => "synthetic-rotated-sarvam"},
               options
             )

    assert rotated.version > own.version
    assert {:ok, next} = PlanStartup.new(plan, runtime_options)
    assert stt_key(next) == "synthetic-rotated-sarvam"

    refute next.text_to_speech.asset_cache_identity ==
             overridden.text_to_speech.asset_cache_identity

    assert :ok = ProviderCredentials.delete(tenant.key, own.id, options)
    assert {:ok, restored} = PlanStartup.new(plan, runtime_options)

    assert restored.text_to_speech.asset_cache_identity ==
             inherited.text_to_speech.asset_cache_identity

    assert stt_key(restored) == "synthetic-platform-sarvam"
  end

  defp stt_key(startup) do
    [runtime] = startup.speech_to_text_runtimes |> Map.values() |> Enum.reject(&is_nil/1)
    assert {Vxpipe.CallEngine.Speech.ConversationalSTT, composed} = runtime.provider
    assert Keyword.fetch!(composed, :vad) == false
    assert Keyword.fetch!(composed, :provider) == STTSession
    public = Keyword.fetch!(composed, :options)
    assert Keyword.fetch!(public, :language) == "hi-IN"
    assert Keyword.fetch!(public, :model) == "saaras:v4"
    assert runtime.usage_provider.name == "sarvam"

    runtime.provider_private
    |> Keyword.fetch!(:recognizer_private)
    |> Keyword.fetch!(:config)
    |> Map.fetch!(:api_key)
  end

  defp source do
    %{
      conversation_languages: ["hi"],
      schema_version: Vxpipe.CallEngine.FlowDefinition.schema_version(),
      name: "Sarvam voice",
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      wait_sounds: nil,
      defaults: %{
        model_type: "llm",
        capabilities: %{
          model_inference: %{provider: "fixture", model: "echo"},
          speech_to_text: %{
            provider: "sarvam",
            model: "saaras:v4",
            credential_name: "voice"
          },
          text_to_speech: %{
            provider: "sarvam",
            model: "bulbul:v4-flash",
            credential_name: "voice",
            options: %{voice: "simran_en_customer"}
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
