defmodule Vxpipe.Persistence.CredentialVerificationTest do
  use Vxpipe.Persistence.DataCase, async: false

  alias Vxpipe.Calls.ProviderCredentials

  alias Vxpipe.Persistence.{
    CredentialVerification,
    InstallationKey,
    InstallationKeyStore,
    ProviderCredentialStore,
    TenantWebhookKeys
  }

  alias Vxpipe.Persistence.Schema.{ProviderCredential, Tenant, TenantWebhookKey}

  setup do
    {:ok, root} = InstallationKey.parse(Base.encode16(:crypto.strong_rand_bytes(32)))
    {:ok, first} = InstallationKeyStore.initialize(Repo, root)
    tenant = Repo.insert!(%Tenant{key: "installationtest", name: "test"})
    %{tenant: tenant, root: root, first: first}
  end

  defp verify(ring) do
    {:ok, result} = Repo.transaction(fn -> CredentialVerification.verify(Repo, ring) end)
    result
  end

  test "verification authenticates all keys without changing stored credentials", c do
    :ok = TenantWebhookKeys.provision([repo: Repo, keyring: c.first], c.tenant)
    {:ok, ring} = InstallationKeyStore.rotate(Repo, c.root, c.first.current_key_id)

    {:ok, _} =
      ProviderCredentials.provision(
        c.tenant.key,
        "google",
        "default",
        "api_key",
        %{"api_key" => "synthetic"},
        provider_credential_repository: {ProviderCredentialStore, [repo: Repo, keyring: ring]}
      )

    snapshots = {Repo.all(TenantWebhookKey), Repo.all(ProviderCredential)}

    for id <- Map.keys(ring.keys) do
      wrong = %{ring | keys: Map.put(ring.keys, id, :crypto.strong_rand_bytes(32))}
      assert {:error, :credential_verification_failed} = verify(wrong)
    end

    assert :ok = verify(ring)
    assert snapshots == {Repo.all(TenantWebhookKey), Repo.all(ProviderCredential)}
  end

  test "MCP connections and unclaimed OAuth attempts are verified and each blocks retirement",
       c do
    alias Vxpipe.Persistence.MCP.{ConnectionStore, OAuthAttemptStore}
    ctx = [repo: Repo, keyring: c.first]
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

    {:ok, ring} = InstallationKeyStore.rotate(Repo, c.root, c.first.current_key_id)

    assert {:ok, _} =
             OAuthAttemptStore.issue([repo: Repo, keyring: ring], c.tenant.key, attempt, %{})

    Repo.query!(
      "UPDATE tenant_mcp_oauth_attempts SET expires_at = expires_at + interval '1 second'"
    )

    assert {:error, :credential_verification_failed} = verify(ring)

    Repo.query!(
      "UPDATE tenant_mcp_oauth_attempts SET expires_at = expires_at - interval '1 second'"
    )

    assert :ok = verify(ring)
    assert {:ok, rotated} = InstallationKeyStore.rotate(Repo, c.root, ring.current_key_id)

    for id <- Map.keys(ring.keys),
        do: assert({:error, :key_in_use} = InstallationKeyStore.retire(Repo, c.root, id))

    assert {:ok, %{processed: 1}} = ConnectionStore.reencrypt([repo: Repo, keyring: rotated], 10)
    assert {:ok, _} = InstallationKeyStore.retire(Repo, c.root, c.first.current_key_id)
    assert {:error, :key_in_use} = InstallationKeyStore.retire(Repo, c.root, ring.current_key_id)
    authority = Map.take(attempt, [:user_id, :session_id, :installation_revision, :redirect_uri])

    assert {:ok, _} =
             OAuthAttemptStore.claim(
               [repo: Repo, keyring: rotated],
               c.tenant.key,
               attempt.state,
               authority
             )

    assert {:ok, _} = InstallationKeyStore.retire(Repo, c.root, ring.current_key_id)
  end
end
