defmodule Vxpipe.Console.MiniMaxServiceActivationTest do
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

  alias Vxpipe.Providers.MiniMax.TTSSession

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

  test "published MiniMax calls use a tenant override or the inherited platform key", %{
    options: options
  } do
    assert {:ok, tenant, _} =
             Administration.bootstrap_tenant("MiniMax service", [:admin], options)

    assert {:ok, platform} =
             ProviderCredentials.provision(
               :platform,
               "minimax",
               "voice",
               "api_key",
               %{"api_key" => "synthetic-platform-minimax"},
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

    opening = plan.participants["__entry__"].capabilities.text_to_speech
    assert opening.provider == "minimax" and opening.credential_name == "voice"
    assert {:ok, opening_options} = Vxpipe.CallEngine.CapabilityCatalog.speech_options(opening)
    assert opening_options[:language] == "cmn"
    # A4 interim: the text opening inherits the call TTS. A distinct inline
    # opening voice returns with the Entry override in checkpoint E.
    assert opening_options[:voice] == "English (Library)_A"

    runtime_options = [
      owner: self(),
      credential_source: {ProviderCredentialSource, options},
      agent_runtime:
        Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)
        |> Keyword.fetch!(:agent_runtime),
      text_to_speech: [providers: %{TTSSession => [enabled: true, maximum_requests: 4]}]
    ]

    assert {:ok, inherited} = PlanStartup.new(plan, runtime_options)

    assert Keyword.fetch!(inherited.text_to_speech.provider_private, :config).api_key ==
             "synthetic-platform-minimax"

    assert inherited.text_to_speech.asset_cache_identity["credential"]["id"] == platform.id

    assert {:ok, own} =
             ProviderCredentials.provision(
               tenant.key,
               "minimax",
               "voice",
               "api_key",
               %{"api_key" => "synthetic-tenant-minimax"},
               options
             )

    assert {:ok, overridden} = PlanStartup.new(plan, runtime_options)

    assert Keyword.fetch!(overridden.text_to_speech.provider_private, :config).api_key ==
             "synthetic-tenant-minimax"

    refute overridden.text_to_speech.asset_cache_identity ==
             inherited.text_to_speech.asset_cache_identity

    assert Keyword.fetch!(overridden.text_to_speech.provider_private, :config).language == "cmn"
    refute inspect(overridden) =~ "synthetic-tenant-minimax"
    refute :erlang.term_to_binary(publication) =~ "synthetic-"

    assert :ok = ProviderCredentials.delete(tenant.key, own.id, options)
    assert {:ok, restored} = PlanStartup.new(plan, runtime_options)

    assert restored.text_to_speech.asset_cache_identity ==
             inherited.text_to_speech.asset_cache_identity
  end

  defp source do
    %{
      schema_version: Vxpipe.CallEngine.FlowDefinition.schema_version(),
      name: "MiniMax voice",
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      wait_sounds: nil,
      conversation_languages: ["cmn-Hans-CN", "en-US"],
      defaults: %{
        model_type: "llm",
        capabilities: %{
          model_inference: %{provider: "fixture", model: "echo"},
          speech_to_text: %{provider: "morse", model: "morse"},
          text_to_speech: %{
            provider: "minimax",
            model: "speech-2.8-turbo",
            credential_name: "voice",
            options: %{voice: "English (Library)_A"}
          }
        }
      },
      participants: %{
        "__entry__" => %{type: "entry", opening: %{type: "text", text: "Welcome"}},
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
