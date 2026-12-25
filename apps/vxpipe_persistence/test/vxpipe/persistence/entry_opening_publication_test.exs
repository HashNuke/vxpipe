defmodule Vxpipe.Persistence.EntryOpeningPublicationTest do
  use Vxpipe.Persistence.DataCase, async: false

  alias Vxpipe.Calls

  alias Vxpipe.Calls.{
    Administration,
    FlowAuthoring,
    InstallationOperator,
    ProviderCredentials
  }

  alias Vxpipe.Persistence.{
    CallStore,
    FlowStore,
    CredentialKeyring,
    CredentialStore,
    ProviderCredentialStore
  }

  test "upgrading a human-only call reauthorizes its inherited opening voice and preserves older publications" do
    {:ok, keyring} = CredentialKeyring.new("v1", %{"v1" => :crypto.strong_rand_bytes(32)})

    options = [
      credential_repository: {CredentialStore, Repo},
      flow_repository: {FlowStore, Repo},
      call_repository: {CallStore, Repo},
      provider_credential_repository: {ProviderCredentialStore, [repo: Repo, keyring: keyring]},
      registries: %{host_tools: %{}}
    ]

    {:ok, tenant, issued} =
      Administration.bootstrap_tenant("Opening voice", [:admin, :calls], options)

    {:ok, author} = Administration.authenticate(tenant.key, issued.secret, :admin, options)
    operator = InstallationOperator.authority()

    {:ok, _} =
      ProviderCredentials.provision(
        :platform,
        "deepgram",
        "opening-voice",
        "api_key",
        %{"api_key" => "synthetic-platform"},
        options
      )

    legacy = legacy_source()
    assert {:ok, old} = FlowAuthoring.save(author, tenant.key, legacy, options)
    id = old.flow_id
    assert {:ok, published} = FlowAuthoring.publish(author, tenant.key, id, 1, options)
    route = Enum.find(published.routes, &(&1.participant_ref == "caller"))
    assert {:ok, historical, _token} = Calls.prepare_call(author, route.key, %{}, options)
    assert historical.plan.participants["__entry__"].opening.text == "Welcome"

    assert historical.plan.participants["__entry__"].capabilities.text_to_speech.provider ==
             "morse"

    upgraded =
      legacy
      |> Map.put(:schema_version, "20261128.01")
      |> put_in([:defaults, :capabilities, :text_to_speech], %{
        provider: "deepgram",
        model: "flux-haley-en",
        credential_name: "opening-voice",
        options: %{encoding: "linear16", sample_rate: 48_000}
      })

    update_options = Keyword.put(options, :flow_id, id)

    assert {:error,
            %{
              code: :provider_service_forbidden,
              details: %{"path" => ["defaults", "capabilities", "text_to_speech"]}
            }} =
             FlowAuthoring.save(author, tenant.key, upgraded, update_options)

    assert {:ok, %{revision: 2}} =
             FlowAuthoring.save(operator, tenant.key, upgraded, update_options)

    assert {:error, %{code: :provider_service_forbidden}} =
             FlowAuthoring.publish(author, tenant.key, id, 2, options)

    assert {:ok, _} = FlowAuthoring.publish(operator, tenant.key, id, 2, options)
    assert {:ok, restored} = FlowAuthoring.publish(author, tenant.key, id, 1, options)
    assert restored.flow_definition["defaults"]["capabilities"]["text_to_speech"]["provider"] == "morse"
  end

  defp legacy_source do
    human = %{
      type: "human",
      connection: %{service: "web", mode: "receive", admission: "start_call"}
    }

    %{
      schema_version: "20261128.01",
      incoming_call: %{caller: "caller", handled_by: "receiver"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{provider: "morse", model: "morse"},
          text_to_speech: %{provider: "morse", model: "morse"}
        }
      },
      participants: %{
        "__entry__" => %{type: "entry", opening: %{type: "text", text: "Welcome"}},
        "caller" => human,
        "receiver" => human
      },
      wait_sounds: nil
    }
  end
end
