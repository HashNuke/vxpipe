defmodule Vxpipe.Calls.PlatformMCPTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Calls.{
    MCPConnections,
    MCPOAuthAttempts,
    SavedMCPCompilationCatalog,
    MCPRuntimeCatalog,
    MCPRuntimeCredentials
  }

  alias Vxpipe.Calls.Test.{MCPRepositoryFixture, MCPProbeFixture, MCPOAuthAttemptFixture}
  alias Vxpipe.Identity.Principal
  alias Vxpipe.CallEngine.RemoteMCP.IntegrationCatalog

  @tenant "AAAAAAAAAAAAAAAA"
  setup do
    platform_principal = %Principal{
      user_public_id: "user",
      session_public_id: "session",
      account_kind: :member,
      grants: MapSet.new(~w(platform_services.read platform_services.write)),
      assigned_tenants: %{}
    }

    tenant_principal = %Principal{
      user_public_id: "user",
      session_public_id: "session",
      account_kind: :member,
      grants: MapSet.new(~w(tenant_services.read tenant_services.write)),
      assigned_tenants: %{@tenant => :read_write}
    }

    %{platform: platform_principal, tenant: tenant_principal}
  end

  test "platform connect uses platform_services.write and lists with owner_scope", data do
    input = %{
      "endpoint" => "https://platform.example.test/mcp",
      "auth_method" => "bearer",
      "credentials" => %{"token" => "synthetic"}
    }

    checked = %Vxpipe.Calls.ResolvedMCPConnection{
      connection: %{
        endpoint: input["endpoint"],
        endpoint_identity: input["endpoint"],
        auth_method: "bearer",
        server_name: "Platform Calendar",
        catalog: [],
        directory_id: nil
      },
      secrets: input["credentials"]
    }

    options = [
      credential_repository: {MCPRepositoryFixture, self()},
      mcp_connection_repository: {MCPRepositoryFixture, self()},
      mcp_connection_probe: {MCPProbeFixture, {self(), {:ok, checked}}},
      refresh_authority: fn -> {:ok, data.platform} end
    ]

    assert {:ok, result} = MCPConnections.connect(data.platform, :platform, input, options)
    assert result.tenant_key == :platform
    assert result.owner_scope == "platform"

    # tenant principal without platform perms cannot create platform records
    tenant_options = Keyword.put(options, :refresh_authority, fn -> {:ok, data.tenant} end)

    assert {:error, :forbidden} =
             MCPConnections.connect(data.tenant, :platform, input, tenant_options)
  end

  test "tenant effective list exposes platform row read-only and tenant writes stay owned",
       data do
    platform_record = %{
      id: "platform-id",
      tenant_key: :platform,
      endpoint: "https://shared.example.test/mcp",
      endpoint_identity: "https://shared.example.test/mcp",
      directory_id: nil,
      directory_entry: nil,
      server_name: "Platform",
      auth_method: "bearer",
      generation: 1,
      status: "connected",
      catalog: [%{"name" => "lookup", "inputSchema" => %{"type" => "object"}}],
      namespace: "mcp_platformid"
    }

    tenant_record = %{
      id: "tenant-id",
      tenant_key: @tenant,
      endpoint: "https://tenant.example.test/mcp",
      endpoint_identity: "https://tenant.example.test/mcp",
      directory_id: nil,
      directory_entry: nil,
      server_name: "Tenant",
      auth_method: "bearer",
      generation: 1,
      status: "connected",
      catalog: [%{"name" => "lookup", "inputSchema" => %{"type" => "object"}}],
      namespace: "mcp_tenantid"
    }

    options = [
      credential_repository: {MCPRepositoryFixture, self()},
      mcp_connection_repository:
        {MCPRepositoryFixture, {self(), {:effective, [platform_record, tenant_record]}}},
      refresh_authority: fn -> {:ok, data.tenant} end
    ]

    assert {:ok, entries} = MCPConnections.list(data.tenant, @tenant, options)
    assert length(entries) == 2
    platform = Enum.find(entries, &(&1.id == "platform-id"))
    tenant_entry = Enum.find(entries, &(&1.id == "tenant-id"))
    assert platform.owner_scope == "platform"
    assert platform.can_edit == false
    assert tenant_entry.owner_scope == "tenant"
    assert tenant_entry.can_edit == true

    # tenant get of platform row is read-only
    assert {:ok, got} = MCPConnections.get(data.tenant, @tenant, "platform-id", options)
    assert got.owner_scope == "platform"
    assert got.can_edit == false

    # tenant cannot mutate inherited platform ID
    assert {:error, :not_found} =
             MCPConnections.disconnect(data.tenant, @tenant, "platform-id", 1, options)
  end

  test "effective runtime inherits platform and tenant override wins by URL hiding", _data do
    platform_record = %{
      id: "platform-id",
      tenant_key: :platform,
      endpoint: "https://shared.example.test/mcp",
      endpoint_identity: "https://shared.example.test/mcp",
      directory_id: nil,
      directory_entry: nil,
      server_name: "Platform",
      auth_method: "bearer",
      generation: 1,
      status: "connected",
      catalog: [%{"name" => "lookup", "inputSchema" => %{"type" => "object"}}],
      namespace: "mcp_platformid"
    }

    # persistence hides shadowed platform when tenant override active; effective list contains only tenant override
    tenant_override = %{
      id: "tenant-override-id",
      tenant_key: @tenant,
      endpoint: "https://shared.example.test/mcp",
      endpoint_identity: "https://shared.example.test/mcp",
      directory_id: nil,
      directory_entry: nil,
      server_name: "Tenant Override",
      auth_method: "bearer",
      generation: 1,
      status: "connected",
      catalog: [%{"name" => "lookup", "inputSchema" => %{"type" => "object"}}],
      namespace: "mcp_tenantoverride"
    }

    options = [
      mcp_connection_repository:
        {Vxpipe.Calls.Test.MCPCatalogFixture, {:ok, [platform_record] ++ []}}
    ]

    # platform-only effective build puts platform in application scope
    assert {:ok, catalog} = SavedMCPCompilationCatalog.build(@tenant, options)
    assert {:ok, _} = IntegrationCatalog.resolve(catalog, @tenant, "platform-id", "lookup")

    override_options = [
      mcp_connection_repository: {Vxpipe.Calls.Test.MCPCatalogFixture, {:ok, [tenant_override]}}
    ]

    assert {:ok, override_catalog} = SavedMCPCompilationCatalog.build(@tenant, override_options)
    # shadowed platform ID no longer resolves; override ID does
    assert {:error, :integration_not_configured} =
             IntegrationCatalog.resolve(override_catalog, @tenant, "platform-id", "lookup")

    assert {:ok, _} =
             IntegrationCatalog.resolve(override_catalog, @tenant, "tenant-override-id", "lookup")
  end

  test "platform OAuth start requires platform_services.write and rechecks at handoff", data do
    prepared = %Vxpipe.Calls.PreparedMCPOAuth{
      authorization_url: "https://auth.test/authorize?state=opaque",
      attributes: %{
        state: String.duplicate("p", 43),
        issuer: "https://auth.test",
        redirect_uri: "https://console.test/oauth/mcp/callback",
        resource: "https://platform.example.test/mcp",
        draft_revision: "draft"
      },
      secrets: %{"code_verifier" => "private"}
    }

    prep_fixture = {Vxpipe.Calls.Test.MCPOAuthPreparationFixture, {self(), {:ok, prepared}}}

    base_options = [
      credential_repository: {MCPRepositoryFixture, self()},
      mcp_connection_repository: {MCPRepositoryFixture, self()},
      mcp_oauth_preparation: prep_fixture,
      mcp_oauth_attempt_repository: {MCPOAuthAttemptFixture, self()},
      refresh_authority: fn -> {:ok, data.platform} end,
      installation_identity: fn -> {:ok, %{origin: "https://console.test", revision: 2}} end
    ]

    input = %{
      "endpoint" => "https://platform.example.test/mcp",
      "revision" => "draft",
      "auth_method" => "cimd"
    }

    assert {:ok, result} = MCPOAuthAttempts.start(data.platform, :platform, input, base_options)
    assert result.connection_id != nil

    # tenant principal cannot start platform attempts
    tenant_options = Keyword.put(base_options, :refresh_authority, fn -> {:ok, data.tenant} end)

    assert {:error, :forbidden} =
             MCPOAuthAttempts.start(data.tenant, :platform, input, tenant_options)
  end

  test "stale platform selection fails closed after override", _data do
    saved_platform = %Vxpipe.Calls.ResolvedMCPConnection{
      connection: %{
        id: "platform-id",
        tenant_key: :platform,
        generation: 1,
        status: "connected",
        endpoint: "https://shared.example.test/mcp",
        auth_method: "bearer"
      },
      secrets: %{"token" => "stale"}
    }

    agent = start_supervised!({Agent, fn -> saved_platform end})
    repository = {Vxpipe.Calls.Test.MCPRuntimeFixture, {self(), agent}}

    # requesting tenant asks for platform-id, but persistence now hides it (override active) -> not found
    Agent.update(agent, fn _ ->
      %Vxpipe.Calls.ResolvedMCPConnection{
        connection: %{
          id: "other-id",
          tenant_key: @tenant,
          generation: 1,
          status: "connected",
          endpoint: "https://shared.example.test/mcp",
          auth_method: "bearer"
        },
        secrets: %{"token" => "override"}
      }
    end)

    options = [
      mcp_connection_repository: repository,
      mcp_oauth_grant_repository: repository,
      mcp_oauth_refresh: repository,
      now: fn -> ~U[2026-11-06 12:00:00Z] end
    ]

    assert {:error, :mcp_connection_unavailable} =
             MCPRuntimeCredentials.resolve(@tenant, "platform-id", 1, options)
  end

  test "console default arities exist for tenant reads", _data do
    Code.ensure_loaded!(MCPConnections)
    assert function_exported?(MCPConnections, :get, 3)
    assert function_exported?(MCPConnections, :get, 4)
    assert function_exported?(MCPConnections, :list, 2)
    assert function_exported?(MCPConnections, :list, 3)
  end

  test "direct platform listing is rejected while tenant listing still validates", data do
    listing = %{
      "directory_id" => "public",
      "integration_id" => "calendar",
      "entry_revision" => 1,
      "page" => %{"scope" => "tenant", "limit" => 20}
    }

    preflight_options = [
      credential_repository: {MCPRepositoryFixture, self()},
      mcp_preflight:
        {MCPProbeFixture,
         {self(), {:ok, %{endpoint: "https://mcp.example.test/mcp", revision: "draft-1"}}}},
      refresh_authority: fn -> {:ok, data.platform} end
    ]

    assert {:error, :invalid_mcp_listing} =
             MCPConnections.preflight(
               data.platform,
               :platform,
               %{
                 "listing" => listing,
                 "revision" => "draft-1"
               },
               preflight_options
             )

    refute_received {:mcp_preflight, :platform, _}

    connect_options = [
      credential_repository: {MCPRepositoryFixture, self()},
      mcp_connection_repository: {MCPRepositoryFixture, self()},
      mcp_connection_probe: {MCPProbeFixture, {self(), {:error, :mcp_connection_failed}}},
      refresh_authority: fn -> {:ok, data.platform} end
    ]

    assert {:error, :invalid_mcp_listing} =
             MCPConnections.connect(
               data.platform,
               :platform,
               %{"listing" => listing, "credentials" => %{"token" => "synthetic"}},
               connect_options
             )

    refute_received {:mcp_probe, :platform, _}

    oauth_options = [
      credential_repository: {MCPRepositoryFixture, self()},
      mcp_connection_repository: {MCPRepositoryFixture, self()},
      mcp_oauth_preparation:
        {Vxpipe.Calls.Test.MCPOAuthPreparationFixture,
         {self(), {:error, :oauth_preparation_failed}}},
      mcp_oauth_attempt_repository: {MCPOAuthAttemptFixture, self()},
      refresh_authority: fn -> {:ok, data.platform} end,
      installation_identity: fn -> {:ok, %{origin: "https://console.test", revision: 1}} end
    ]

    assert {:error, :invalid_mcp_listing} =
             MCPOAuthAttempts.start(
               data.platform,
               :platform,
               %{"listing" => listing, "revision" => "draft-1", "credentials" => %{}},
               oauth_options
             )

    # Tenant-listed regression: same listing shape validates for binary owner.
    assert :ok = Vxpipe.Calls.MCPPlatformListing.check(@tenant, %{"listing" => listing})

    assert :ok =
             Vxpipe.Calls.MCPPlatformListing.check(@tenant, %{
               "endpoint" => "https://mcp.example.test/mcp"
             })

    assert {:error, :invalid_mcp_listing} =
             Vxpipe.Calls.MCPPlatformListing.check(:platform, %{"listing" => listing})

    assert :ok =
             Vxpipe.Calls.MCPPlatformListing.check(:platform, %{
               "endpoint" => "https://mcp.example.test/mcp"
             })
  end

  test "tenant detail uses exact local get and inherited entries expose safe metadata", data do
    observer = self()

    local = %{
      id: "local-id",
      tenant_key: @tenant,
      endpoint: "https://tenant.example.test/mcp",
      endpoint_identity: "https://tenant.example.test/mcp",
      directory_id: nil,
      directory_entry: nil,
      server_name: "Local Exact",
      auth_method: "oauth",
      oauth: %{"registration_method" => "dcr", "grant_type" => "authorization_code"},
      generation: 1,
      status: "connected",
      catalog: [%{"name" => "lookup", "inputSchema" => %{"type" => "object"}}],
      namespace: "mcp_localid"
    }

    platform_row = %{
      id: "platform-id",
      tenant_key: :platform,
      endpoint: "https://shared.example.test/mcp",
      endpoint_identity: "https://shared.example.test/mcp",
      directory_id: nil,
      directory_entry: nil,
      server_name: "Platform",
      auth_method: "bearer",
      generation: 1,
      status: "connected",
      catalog: [%{"name" => "lookup", "inputSchema" => %{"type" => "object"}}],
      namespace: "mcp_platformid"
    }

    repository =
      {Vxpipe.Calls.Test.MCPExactOwnerFixture, {observer, local, [local, platform_row]}}

    options = [
      credential_repository: {MCPRepositoryFixture, self()},
      mcp_connection_repository: repository,
      refresh_authority: fn -> {:ok, data.tenant} end
    ]

    assert {:ok, got} = MCPConnections.get(data.tenant, @tenant, "local-id", options)
    assert got.server_name == "Local Exact"
    assert got.oauth == %{"registration_method" => "dcr", "grant_type" => "authorization_code"}
    assert got.owner_scope == "tenant"
    assert got.can_edit == true
    assert_received {:exact_get, @tenant, "local-id"}

    assert {:ok, inherited} = MCPConnections.get(data.tenant, @tenant, "platform-id", options)
    assert inherited.server_name == "Platform"
    assert inherited.owner_scope == "platform"
    assert inherited.can_edit == false
    refute Map.get(inherited, :oauth)
  end

  test "inherited selections stay pinned to the consuming tenant across prepare and use" do
    tenant_a = "AAAAAAAAAAAAAAAA"
    tenant_b = "BBBBBBBBBBBBBBBB"

    platform_record = %{
      id: "platform-id",
      tenant_key: :platform,
      generation: 1,
      status: "connected",
      endpoint: "https://shared.example.test/mcp",
      auth_method: "bearer",
      catalog: [%{"name" => "lookup", "inputSchema" => %{"type" => "object"}}]
    }

    assert {:ok, catalog_a} =
             SavedMCPCompilationCatalog.build(tenant_a,
               mcp_connection_repository:
                 {Vxpipe.Calls.Test.MCPCatalogFixture, {:ok, [platform_record]}}
             )

    assert {:ok, catalog_b} =
             SavedMCPCompilationCatalog.build(tenant_b,
               mcp_connection_repository:
                 {Vxpipe.Calls.Test.MCPCatalogFixture, {:ok, [platform_record]}}
             )

    assert {:ok, remote_a} =
             IntegrationCatalog.resolve(catalog_a, tenant_a, "platform-id", "lookup")

    assert remote_a.scope == {:tenant, tenant_a}

    assert {:error, :integration_not_configured} =
             IntegrationCatalog.resolve(catalog_a, tenant_b, "platform-id", "lookup")

    assert {:ok, remote_b} =
             IntegrationCatalog.resolve(catalog_b, tenant_b, "platform-id", "lookup")

    assert remote_b.scope == {:tenant, tenant_b}

    assert {:error, :integration_not_configured} =
             IntegrationCatalog.resolve(catalog_b, tenant_a, "platform-id", "lookup")

    saved = %Vxpipe.Calls.ResolvedMCPConnection{
      connection: Map.merge(platform_record, %{server_name: "Platform"}),
      secrets: %{"token" => "private-platform"}
    }

    agent_a = start_supervised!({Agent, fn -> saved end}, id: :platform_agent_a)
    agent_b = start_supervised!({Agent, fn -> saved end}, id: :platform_agent_b)

    options_a = [
      mcp_connection_repository: {Vxpipe.Calls.Test.MCPRuntimeFixture, {self(), agent_a}},
      mcp_runtime_resolver: {Vxpipe.Calls.Test.MCPRuntimeFixture, {self(), agent_a}}
    ]

    options_b = [
      mcp_connection_repository: {Vxpipe.Calls.Test.MCPRuntimeFixture, {self(), agent_b}},
      mcp_runtime_resolver: {Vxpipe.Calls.Test.MCPRuntimeFixture, {self(), agent_b}}
    ]

    plan_a = %{
      tenant_id: tenant_a,
      participants: %{"assistant" => %{tools: %{"lookup" => %{type: :mcp, remote: remote_a}}}}
    }

    plan_b = %{
      tenant_id: tenant_b,
      participants: %{"assistant" => %{tools: %{"lookup" => %{type: :mcp, remote: remote_b}}}}
    }

    assert {:ok, _} = MCPRuntimeCatalog.build(plan_a, options_a)
    assert {:ok, _} = MCPRuntimeCatalog.build(plan_b, options_b)

    cross_plan = %{
      tenant_id: tenant_b,
      participants: %{"assistant" => %{tools: %{"lookup" => %{type: :mcp, remote: remote_a}}}}
    }

    assert {:error, :mcp_connection_unavailable} = MCPRuntimeCatalog.build(cross_plan, options_b)
  end
end
