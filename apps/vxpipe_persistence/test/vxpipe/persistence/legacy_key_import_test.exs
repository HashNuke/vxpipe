defmodule Vxpipe.Persistence.LegacyKeyImportTest do
  use Vxpipe.Persistence.DataCase, async: false

  alias Vxpipe.Calls.ProviderCredentials

  alias Vxpipe.Persistence.{
    CredentialKeyring,
    InstallationKey,
    InstallationKeyStore,
    ProviderCredentialStore,
    TenantWebhookKeys
  }

  alias Vxpipe.Persistence.Schema.{ProviderCredential, Tenant, TenantWebhookKey}

  setup do
    {:ok, root} = InstallationKey.parse(Base.encode16(:crypto.strong_rand_bytes(32)))
    keys = Map.new(~w(old current), &{&1, :crypto.strong_rand_bytes(32)})
    {:ok, legacy} = CredentialKeyring.new("current", keys)
    tenant = Repo.insert!(%Tenant{key: "installationtest", name: "test"})
    %{tenant: tenant, root: root, legacy: legacy}
  end

  test "adoption is explicit and allowed only without protected rows", c do
    assert {:error, :key_import_required} = InstallationKeyStore.initialize(Repo, c.root)
    assert {:ok, ring} = InstallationKeyStore.adopt(Repo, c.root)
    assert {:ok, ^ring} = InstallationKeyStore.adopt(Repo, c.root)

    assert {:error, :key_import_conflict} =
             InstallationKeyStore.import_legacy(Repo, c.root, c.legacy)
  end

  test "import authenticates old and active keys, preserves ciphertext and permits safe retries",
       c do
    old = %{c.legacy | current_key_id: "old"}
    :ok = TenantWebhookKeys.provision([repo: Repo, keyring: old], c.tenant)

    {:ok, _} =
      ProviderCredentials.provision(
        c.tenant.key,
        "google",
        "default",
        "api_key",
        %{"api_key" => "synthetic"},
        provider_credential_repository: {ProviderCredentialStore, [repo: Repo, keyring: c.legacy]}
      )

    snapshots = {Repo.all(TenantWebhookKey), Repo.all(ProviderCredential)}
    assert {:error, :key_import_required} = InstallationKeyStore.adopt(Repo, c.root)
    {:ok, missing} = CredentialKeyring.new("current", Map.take(c.legacy.keys, ["current"]))

    assert {:error, :missing_referenced_key} =
             InstallationKeyStore.import_legacy(Repo, c.root, missing)

    for id <- ~w(current old) do
      wrong = %{c.legacy | keys: Map.put(c.legacy.keys, id, :crypto.strong_rand_bytes(32))}

      assert {:error, :legacy_authentication_failed} =
               InstallationKeyStore.import_legacy(Repo, c.root, wrong)

      assert [[0]] = Repo.query!("SELECT revision FROM installation_keys").rows
    end

    for _ <- 1..2 do
      assert {:ok, imported} = InstallationKeyStore.import_legacy(Repo, c.root, c.legacy)
      assert imported == c.legacy
      assert snapshots == {Repo.all(TenantWebhookKey), Repo.all(ProviderCredential)}
    end

    assert {:ok, loaded} = InstallationKeyStore.initialize(Repo, c.root)
    assert loaded == c.legacy
    assert {:error, :key_import_conflict} = InstallationKeyStore.import_legacy(Repo, c.root, old)
    assert [[1]] = Repo.query!("SELECT revision FROM installation_keys").rows
  end

  test "MCP connections and unclaimed OAuth attempts survive import and each blocks retirement", c do
    alias Vxpipe.Persistence.MCP.{ConnectionStore, OAuthAttemptStore}
    ctx = [repo: Repo, keyring: c.legacy]
    url = "https://mcp.example.test/mcp"

    attrs = %{
      endpoint: url,
      endpoint_identity: url,
      directory_id: "calendar",
      server_name: "Calendar",
      auth_method: "bearer",
      catalog: []
    }

    assert {:ok, _} = ConnectionStore.create(ctx, c.tenant.key, attrs, %{"token" => "synthetic"})

    attempt = %{
      connection_id: Ecto.UUID.generate(),
      generation: 1,
      user_id: "user",
      session_id: "session",
      issuer: "https://auth.example.test",
      redirect_uri: "https://console.example.test/oauth/mcp/callback",
      resource: url,
      draft_revision: "draft-1",
      installation_revision: 2,
      expires_at: DateTime.add(DateTime.utc_now(), 300),
      state: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    }

    previous = %{c.legacy | current_key_id: "old"}

    assert {:ok, _} =
             OAuthAttemptStore.issue([repo: Repo, keyring: previous], c.tenant.key, attempt, %{})

    Repo.query!(
      "UPDATE tenant_mcp_oauth_attempts SET expires_at = expires_at + interval '1 second'"
    )

    assert {:error, :legacy_authentication_failed} =
             InstallationKeyStore.import_legacy(Repo, c.root, c.legacy)

    assert [[0]] = Repo.query!("SELECT revision FROM installation_keys").rows

    Repo.query!(
      "UPDATE tenant_mcp_oauth_attempts SET expires_at = expires_at - interval '1 second'"
    )

    assert {:ok, _} = InstallationKeyStore.import_legacy(Repo, c.root, c.legacy)
    assert {:ok, rotated} = InstallationKeyStore.rotate(Repo, c.root, "current")

    for id <- ~w(current old),
        do: assert({:error, :key_in_use} = InstallationKeyStore.retire(Repo, c.root, id))

    assert {:ok, %{processed: 1}} = ConnectionStore.reencrypt([repo: Repo, keyring: rotated], 10)
    assert {:ok, _} = InstallationKeyStore.retire(Repo, c.root, "current")
    assert {:error, :key_in_use} = InstallationKeyStore.retire(Repo, c.root, "old")
    authority = Map.take(attempt, [:user_id, :session_id, :installation_revision, :redirect_uri])

    assert {:ok, _} =
             OAuthAttemptStore.claim(
               [repo: Repo, keyring: rotated],
               c.tenant.key,
               attempt.state,
               authority
             )

    assert {:ok, _} = InstallationKeyStore.retire(Repo, c.root, "old")
  end
end
