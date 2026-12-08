defmodule Vxpipe.Persistence.MorseCredentialStoreTest do
  use Vxpipe.Persistence.DataCase, async: false

  alias Vxpipe.Calls.{Administration, ProviderCredentials}
  alias Vxpipe.Persistence.{CredentialKeyring, CredentialStore, ProviderCredentialStore, Repo}

  setup do
    {:ok, tenant, _issued} =
      Administration.bootstrap_tenant("Morse connection test tenant", [:admin],
        credential_repository: {CredentialStore, Repo}
      )

    {:ok, keyring} =
      CredentialKeyring.new("morse-test-v1", %{"morse-test-v1" => :crypto.strong_rand_bytes(32)})

    context = [repo: Repo, keyring: keyring]
    previous = Application.fetch_env(:vxpipe_providers, :morse_code_api)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:vxpipe_providers, :morse_code_api, value)
        :error -> Application.delete_env(:vxpipe_providers, :morse_code_api)
      end
    end)

    [
      tenant: tenant,
      context: context,
      options: [provider_credential_repository: {ProviderCredentialStore, context}]
    ]
  end

  test "key-only settings show the actual configured origin, never a misrepresenting default",
       data do
    Application.put_env(:vxpipe_providers, :morse_code_api,
      base_url: "https://morse.example.test",
      allow_http?: false
    )

    assert {:ok, _saved} =
             ProviderCredentials.provision(
               data.tenant.key,
               "morse_code_api",
               "default",
               "api_key",
               %{"api_key" => "synthetic-key-4321"},
               data.options
             )

    assert {:ok, %{bindings: [binding]}} =
             ProviderCredentialStore.list_bindings(data.context, data.tenant.key)

    assert binding.provider == "morse_code_api"
    assert binding.settings == %{"base_url" => "https://morse.example.test"}
    refute binding.settings["base_url"] == "https://morsecode.vxpipe.com"

    # Without operator configuration there is no origin to show: report an
    # explicit empty choice rather than a hosted default.
    Application.delete_env(:vxpipe_providers, :morse_code_api)

    assert {:ok, %{bindings: [unconfigured]}} =
             ProviderCredentialStore.list_bindings(data.context, data.tenant.key)

    assert unconfigured.settings == %{}
    assert unconfigured.saved_fields == ["api_key"]
  end

  test "stored explicit URLs remain loadable for editing after trust is removed", data do
    Application.put_env(:vxpipe_providers, :morse_code_api,
      base_url: "https://morse.example.test",
      allow_http?: false
    )

    assert {:ok, saved} =
             ProviderCredentials.provision(
               data.tenant.key,
               "morse_code_api",
               "default",
               "api_key",
               %{"base_url" => "https://morse.example.test"},
               data.options
             )

    assert {:ok, %{bindings: [before]}} =
             ProviderCredentialStore.list_bindings(data.context, data.tenant.key)

    assert before.settings == %{"base_url" => "https://morse.example.test"}

    # Operator stops trusting the stored origin: the binding stays readable
    # with its stored URL so it can be edited, instead of collapsing to empty.
    Application.put_env(:vxpipe_providers, :morse_code_api,
      base_url: "https://other-morse.example",
      allow_http?: false
    )

    assert {:ok, %{bindings: [untrusted]}} =
             ProviderCredentialStore.list_bindings(data.context, data.tenant.key)

    assert untrusted.settings == %{"base_url" => "https://morse.example.test"}
    assert untrusted.status == :unavailable

    assert {:ok, resolved} =
             ProviderCredentialStore.resolve_owned(data.context, data.tenant.key, saved.id)

    assert resolved.payload == %{"base_url" => "https://morse.example.test"}
  end

  test "saving a new or changed URL enforces trust and drops the legacy key", data do
    Application.put_env(:vxpipe_providers, :morse_code_api,
      base_url: "https://morse.example.test",
      allow_http?: false
    )

    # New untrusted URLs fail closed before persistence.
    assert {:error, :invalid_provider_auth} =
             ProviderCredentials.provision(
               data.tenant.key,
               "morse_code_api",
               "default",
               "api_key",
               %{"base_url" => "https://evil.example"},
               data.options
             )

    assert {:ok, key_only} =
             ProviderCredentials.provision(
               data.tenant.key,
               "morse_code_api",
               "default",
               "api_key",
               %{"api_key" => "legacy-key-4321"},
               data.options
             )

    # Migrating a saved key-only connection to an explicit URL drops the key.
    assert {:ok, migrated} =
             ProviderCredentialStore.replace(
               data.context,
               data.tenant.key,
               key_only.id,
               "morse_code_api",
               "api_key",
               %{"base_url" => "https://morse.example.test"},
               %{},
               nil
             )

    assert {:ok, resolved} =
             ProviderCredentials.resolve(
               data.tenant.key,
               "morse_code_api",
               "default",
               data.options
             )

    assert resolved.payload == %{"base_url" => "https://morse.example.test"}
    assert resolved.credential.id == migrated.id
    refute Map.has_key?(resolved.payload, "api_key")

    assert {:ok, %{bindings: [binding]}} =
             ProviderCredentialStore.list_bindings(data.context, data.tenant.key)

    assert binding.settings == %{"base_url" => "https://morse.example.test"}
    assert binding.saved_fields == []
    assert binding.secret_hints == %{}

    # A changed URL to an untrusted origin is rejected.
    assert {:error, :invalid_provider_auth} =
             ProviderCredentialStore.replace(
               data.context,
               data.tenant.key,
               key_only.id,
               "morse_code_api",
               "api_key",
               %{"base_url" => "https://evil.example"},
               %{},
               nil
             )

    # Re-saving the unchanged stored URL while it is untrusted stays allowed
    # so the record remains editable; trust is enforced on change and fetch.
    Application.put_env(:vxpipe_providers, :morse_code_api,
      base_url: "https://other-morse.example",
      allow_http?: false
    )

    assert {:ok, _same} =
             ProviderCredentialStore.replace(
               data.context,
               data.tenant.key,
               key_only.id,
               "morse_code_api",
               "api_key",
               %{"base_url" => "https://morse.example.test"},
               %{},
               nil
             )
  end
end
