defmodule Vxpipe.Persistence.MCP.PlatformStorageTest do
  use Vxpipe.Persistence.DataCase, async: false
  import Ecto.Query

  alias Vxpipe.Calls.Administration
  alias Vxpipe.Persistence.{CredentialKeyring, CredentialStore, Repo}
  alias Vxpipe.Persistence.MCP.{ConnectionStore, OAuthAttemptStore, OAuthGrantStore, SecretCipher}
  alias Vxpipe.Persistence.MCP.CatalogRefreshStore
  alias Vxpipe.Persistence.Schema.MCPConnection

  @now ~U[2026-12-05 00:00:00.000000Z]

  setup do
    {:ok, tenant, _} =
      Administration.bootstrap_tenant("Platform storage tenant", [:admin],
        credential_repository: {CredentialStore, Repo}
      )

    {:ok, keyring} = CredentialKeyring.new("key", %{"key" => :crypto.strong_rand_bytes(32)})
    context = [repo: Repo, keyring: keyring, now: fn -> @now end]

    attributes = %{
      endpoint: "https://platform.example.test/mcp",
      endpoint_identity: "https://platform.example.test/mcp",
      server_name: "Platform tools",
      auth_method: "bearer",
      catalog: []
    }

    %{tenant: tenant.key, context: context, attributes: attributes}
  end

  test "platform ciphertext uses a distinct envelope without changing tenant identities", data do
    keyring = Keyword.fetch!(data.context, :keyring)

    tenant_identity = %{
      tenant_key: data.tenant,
      connection_id: Ecto.UUID.generate(),
      generation: 1,
      auth_method: "bearer",
      purpose: "connection"
    }

    platform_identity = %{tenant_identity | tenant_key: :platform}
    sentinel_identity = %{tenant_identity | tenant_key: "platform"}

    assert {:ok, "key", <<1, _::binary>> = tenant_envelope} =
             SecretCipher.encrypt(keyring, tenant_identity, %{"token" => "t"})

    assert {:ok, %{"token" => "t"}} =
             SecretCipher.decrypt(keyring, tenant_identity, "key", tenant_envelope)

    assert {:ok, "key", <<2, _::binary>> = platform_envelope} =
             SecretCipher.encrypt(keyring, platform_identity, %{"token" => "p"})

    assert {:ok, %{"token" => "p"}} =
             SecretCipher.decrypt(keyring, platform_identity, "key", platform_envelope)

    assert {:error, :mcp_secret_unreadable} =
             SecretCipher.decrypt(keyring, sentinel_identity, "key", platform_envelope)

    assert {:ok, "key", <<1, _::binary>> = sentinel_envelope} =
             SecretCipher.encrypt(keyring, sentinel_identity, %{"token" => "s"})

    assert {:error, :mcp_secret_unreadable} =
             SecretCipher.decrypt(keyring, platform_identity, "key", sentinel_envelope)
  end

  test "platform connections are managed by exact :platform owner", data do
    assert {:ok, connection} =
             ConnectionStore.create(data.context, :platform, data.attributes, %{
               "token" => "platform-secret"
             })

    assert connection.tenant_key == :platform
    assert {:ok, [^connection]} = ConnectionStore.list(data.context, :platform)
    assert {:ok, []} = ConnectionStore.list(data.context, data.tenant)

    assert {:ok, resolved} = ConnectionStore.resolve(data.context, :platform, connection.id)
    assert resolved.connection.tenant_key == :platform
    assert resolved.secrets == %{"token" => "platform-secret"}

    assert {:error, :mcp_connection_not_found} =
             ConnectionStore.resolve(data.context, data.tenant, connection.id)

    # The string "platform" is a tenant key lookup, not a sentinel: writes fail as
    # an unknown tenant instead of creating a platform row, and reads come back
    # empty, exactly like any other unknown tenant key in exact-owner management.
    assert {:error, :tenant_not_found} =
             ConnectionStore.create(data.context, "platform", data.attributes, %{})

    assert {:ok, []} = ConnectionStore.list(data.context, "platform")
    assert {:ok, []} = ConnectionStore.list(data.context, "platform-unknown-tenant-key")
  end

  test "tenant and platform share an endpoint with per-owner duplicates", data do
    assert {:ok, platform} =
             ConnectionStore.create(data.context, :platform, data.attributes, %{})

    assert {:ok, tenant} = ConnectionStore.create(data.context, data.tenant, data.attributes, %{})

    assert {:error, {:mcp_connection_exists, id}} =
             ConnectionStore.create(data.context, :platform, data.attributes, %{})

    assert id == platform.id

    assert {:error, {:mcp_connection_exists, other}} =
             ConnectionStore.create(data.context, data.tenant, data.attributes, %{})

    assert other == tenant.id
  end

  test "only an existing consumer can inherit or submit against a platform grant", data do
    {:ok, platform} = ConnectionStore.create(data.context, :platform, data.attributes, %{})

    assert {:error, _} = ConnectionStore.resolve_effective(data.context, "unknown", platform.id)
    assert {:error, _} = ConnectionStore.list_effective(data.context, "unknown")

    assert {:error, _} =
             ConnectionStore.authorize_effective(data.context, "unknown", platform.id, 1)

    assert :ok = ConnectionStore.authorize_effective(data.context, data.tenant, platform.id, 1)

    {:ok, private} = ConnectionStore.create(data.context, data.tenant, data.attributes, %{})
    Repo.delete!(Repo.get_by!(Vxpipe.Persistence.Schema.Tenant, key: data.tenant))
    assert {:ok, [^platform]} = ConnectionStore.list(data.context, :platform)
    refute Repo.get_by(Vxpipe.Persistence.Schema.MCPConnection, public_id: private.id)
    assert {:error, _} = ConnectionStore.resolve_effective(data.context, data.tenant, platform.id)

    assert {:error, _} =
             ConnectionStore.authorize_effective(data.context, data.tenant, platform.id, 1)
  end

  test "effective selection prefers tenant and resolve rejects shadowed platform ids", data do
    assert {:ok, platform} =
             ConnectionStore.create(data.context, :platform, data.attributes, %{})

    assert {:ok, []} = ConnectionStore.list(data.context, data.tenant)
    assert {:ok, [effective]} = ConnectionStore.list_effective(data.context, data.tenant)
    assert effective.id == platform.id
    assert effective.tenant_key == :platform

    assert {:ok, tenant} = ConnectionStore.create(data.context, data.tenant, data.attributes, %{})

    assert {:ok, [visible]} = ConnectionStore.list_effective(data.context, data.tenant)
    assert visible.id == tenant.id
    assert visible.tenant_key == data.tenant

    assert {:ok, resolved} =
             ConnectionStore.resolve_effective(data.context, data.tenant, tenant.id)

    assert resolved.connection.tenant_key == data.tenant

    assert {:error, :mcp_connection_not_found} =
             ConnectionStore.resolve_effective(data.context, data.tenant, platform.id)
  end

  test "disconnecting a shared account preserves a tenant's own grant", data do
    {:ok, shared} = ConnectionStore.create(data.context, :platform, data.attributes, %{})

    {:ok, local} =
      ConnectionStore.create(data.context, data.tenant, data.attributes, %{"token" => "local"})

    assert {:ok, _} =
             ConnectionStore.revoke(data.context, :platform, shared.id, shared.generation)

    assert {:ok, [^local]} = ConnectionStore.list_effective(data.context, data.tenant)

    assert {:ok, %{secrets: %{"token" => "local"}}} =
             ConnectionStore.resolve_effective(data.context, data.tenant, local.id)
  end

  test "platform oauth attempts locate and claim by exact owner", data do
    state = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    attributes = %{
      connection_id: Ecto.UUID.generate(),
      generation: 1,
      user_id: "user",
      session_id: "session",
      issuer: "https://auth.example.test",
      redirect_uri: "https://console.example.test/oauth/mcp/callback",
      resource: "https://platform.example.test/mcp",
      draft_revision: "draft-1",
      installation_revision: 2,
      expires_at: DateTime.add(@now, 300),
      state: state
    }

    authority =
      Map.take(attributes, [:user_id, :session_id, :installation_revision, :redirect_uri])

    assert {:ok, _} = OAuthAttemptStore.issue(data.context, :platform, attributes, %{})
    assert {:ok, :platform} = OAuthAttemptStore.locate(data.context, state, authority)

    assert {:ok, claimed} = OAuthAttemptStore.claim(data.context, :platform, state, authority)
    assert claimed.attempt.connection_id == attributes.connection_id
  end

  test "background catalog refresh enqueues and fetches platform rows by actual owner", data do
    start_supervised!(
      {Oban, name: Vxpipe.Persistence.TestPlatformCatalogJobs, repo: Repo, testing: :manual}
    )

    policy = [expiry_seconds: 3_600, reschedule_after_seconds: 1_800, batch_size: 1]

    context =
      data.context
      |> Keyword.put(:oban, Vxpipe.Persistence.TestPlatformCatalogJobs)
      |> Keyword.delete(:keyring)

    stale = fn owner, n ->
      endpoint = "https://catalog-#{n}-#{System.unique_integer([:positive])}.example.test/mcp"

      {:ok, connection} =
        ConnectionStore.create(
          Keyword.put(data.context, :now, fn -> DateTime.add(@now, -7_200) end),
          owner,
          %{
            endpoint: endpoint,
            endpoint_identity: endpoint,
            server_name: "Catalog",
            auth_method: "bearer",
            catalog: []
          },
          %{}
        )

      connection
    end

    tenant_connection = stale.(data.tenant, 1)
    platform_connection = stale.(:platform, 2)

    assert {:ok, 1} = CatalogRefreshStore.enqueue_due(context, policy)
    assert {:ok, 1} = CatalogRefreshStore.enqueue_due(context, policy)

    wanted = MapSet.new([tenant_connection.id, platform_connection.id])

    jobs =
      Repo.all(from(j in Oban.Job, order_by: j.id))
      |> Enum.filter(&(&1.args["connection_id"] in wanted))

    assert length(jobs) == 2

    tenants = Enum.map(jobs, & &1.args["tenant"])
    assert data.tenant in tenants
    assert nil in tenants

    platform_job = Enum.find(jobs, &(&1.args["tenant"] == nil))
    assert platform_job.args["platform"] == true
    assert platform_job.args["connection_id"] == platform_connection.id

    assert {:ok, fetched} =
             CatalogRefreshStore.fetch_due(context, platform_job.args, policy)

    assert fetched.id == platform_connection.id
    assert fetched.tenant_key == :platform

    tenant_job = Enum.find(jobs, &(&1.args["tenant"] == data.tenant))

    assert {:ok, tenant_fetched} =
             CatalogRefreshStore.fetch_due(context, tenant_job.args, policy)

    assert tenant_fetched.id == tenant_connection.id
    assert tenant_fetched.tenant_key == data.tenant
  end

  test "platform oauth grants refresh without touching tenant ciphertext identity", data do
    attributes = %{
      endpoint: "https://grant.example.test/mcp",
      endpoint_identity: "https://grant.example.test/mcp",
      server_name: "Grant",
      auth_method: "oauth",
      catalog: []
    }

    assert {:ok, connection} =
             ConnectionStore.create_oauth(
               data.context,
               :platform,
               Ecto.UUID.generate(),
               attributes,
               %{
                 "access_token" => "old-access",
                 "refresh_token" => "old-refresh",
                 "client_id" => "client"
               }
             )

    before = Repo.get_by!(MCPConnection, public_id: connection.id).encrypted_payload
    assert {:ok, claim} = OAuthGrantStore.claim(data.context, :platform, connection.id, 1, 1)

    assert :ok =
             OAuthGrantStore.complete(data.context, :platform, connection.id, 1, claim.id, %{
               "access_token" => "new-access"
             })

    assert Repo.get_by!(MCPConnection, public_id: connection.id).encrypted_payload != nil
    refute Repo.get_by!(MCPConnection, public_id: connection.id).encrypted_payload == before

    assert {:ok, tenant_connection} =
             ConnectionStore.create(data.context, data.tenant, data.attributes, %{
               "token" => "tenant-secret"
             })

    assert {:ok, resolved} =
             ConnectionStore.resolve(data.context, data.tenant, tenant_connection.id)

    assert resolved.secrets == %{"token" => "tenant-secret"}
  end

  test "effective reads fail closed for unknown tenants and invalid input", data do
    assert {:error, :tenant_not_found} =
             ConnectionStore.list_effective(data.context, "no-such-tenant")

    assert {:error, :invalid_tenant_key} = ConnectionStore.list_effective(data.context, :platform)

    assert {:error, :tenant_not_found} =
             ConnectionStore.resolve_effective(
               data.context,
               "no-such-tenant",
               Ecto.UUID.generate()
             )

    assert {:error, :mcp_connection_not_found} =
             ConnectionStore.resolve_effective(data.context, data.tenant, "not-a-uuid")

    assert {:error, :mcp_connection_not_found} =
             ConnectionStore.authorize_effective(data.context, data.tenant, "not-a-uuid", 1)

    assert {:error, :mcp_connection_not_found} =
             ConnectionStore.authorize_effective(
               data.context,
               "no-such-tenant",
               Ecto.UUID.generate(),
               1
             )
  end

  test "authorize_effective pins the effective generation without loading secrets", data do
    assert {:ok, platform} =
             ConnectionStore.create(data.context, :platform, data.attributes, %{
               "token" => "platform-secret"
             })

    assert :ok =
             ConnectionStore.authorize_effective(
               data.context,
               data.tenant,
               platform.id,
               platform.generation
             )

    assert {:error, :mcp_connection_not_found} =
             ConnectionStore.authorize_effective(
               data.context,
               data.tenant,
               platform.id,
               platform.generation + 1
             )

    assert {:ok, tenant} = ConnectionStore.create(data.context, data.tenant, data.attributes, %{})

    assert :ok =
             ConnectionStore.authorize_effective(data.context, data.tenant, tenant.id, 1)

    assert {:error, :mcp_connection_not_found} =
             ConnectionStore.authorize_effective(
               data.context,
               data.tenant,
               platform.id,
               platform.generation
             )

    assert {:ok, revoked} =
             ConnectionStore.revoke(data.context, data.tenant, tenant.id, tenant.generation)

    assert {:error, :mcp_connection_not_found} =
             ConnectionStore.authorize_effective(
               data.context,
               data.tenant,
               revoked.id,
               revoked.generation
             )
  end
end
