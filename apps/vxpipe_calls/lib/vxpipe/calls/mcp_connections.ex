defmodule Vxpipe.Calls.MCPConnections do
  @moduledoc "Platform-owned and tenant-owned MCP management with tenant effective inheritance."
  alias Vxpipe.Calls.{
    MCPConnectionTarget,
    MCPDiscoveryProposal,
    MCPRuntimeCredentials,
    ProviderAuth,
    Repositories,
    ResolvedMCPConnection,
    UserAuthorization
  }

  alias Vxpipe.Identity.Principal

  @public_fields [
    :id,
    :tenant_key,
    :endpoint,
    :directory_id,
    :directory_entry,
    :server_name,
    :auth_method,
    :generation,
    :status,
    :namespace
  ]
  @probe_errors [
    :invalid_mcp_configuration,
    :invalid_mcp_endpoint,
    :invalid_mcp_authentication,
    :invalid_mcp_listing,
    :mcp_listing_unavailable,
    :mcp_connection_timed_out,
    :mcp_connection_busy,
    :mcp_authentication_required,
    :invalid_own_oauth_configuration,
    :invalid_oauth_issuer,
    :oauth_issuer_required,
    :oauth_machine_grant_required
  ]

  def preflight(principal, owner, input, options \\ []) do
    with :ok <- authorize(principal, owner, :write),
         :ok <- owner_exists(owner, options),
         :ok <- MCPDiscoveryProposal.validate(input),
         :ok <- Vxpipe.Calls.MCPPlatformListing.check(owner, input),
         :ok <- refresh(principal, owner, options),
         {:ok, probe} <- Repositories.fetch(options, :mcp_preflight),
         {:ok, result} <- discover(probe, owner, input, options),
         :ok <- refresh(principal, owner, options) do
      {:ok, result}
    end
  end

  defp discover(probe, owner, %{"connection_id" => _} = input, options),
    do: Vxpipe.Calls.MCPSavedPreflight.discover(probe, owner, input, options)

  defp discover(probe, owner, input, _options) do
    case Repositories.call(probe, :discover, [owner, input]) do
      {:ok, result} ->
        if MCPDiscoveryProposal.matches?(result, input),
          do: {:ok, result},
          else: {:error, :mcp_discovery_unavailable}

      {:error, reason}
      when reason in [
             :invalid_mcp_endpoint,
             :invalid_mcp_preflight,
             :invalid_mcp_listing,
             :mcp_listing_unavailable,
             :invalid_oauth_issuer,
             :mcp_connection_busy,
             :mcp_connection_timed_out
           ] ->
        {:error, reason}

      _failed ->
        {:error, :mcp_discovery_unavailable}
    end
  end

  def get(principal, owner, id, options \\ [])

  def get(principal, :platform = owner, id, options) do
    with :ok <- authorize(principal, owner, :read),
         :ok <- owner_exists(owner, options),
         :ok <- identity(id, 1),
         {:ok, repository} <- Repositories.fetch(options, :mcp_connection_repository),
         {:ok, %{id: ^id, tenant_key: :platform} = record} <-
           Repositories.call(repository, :get, [owner, id]) do
      {:ok,
       record
       |> public()
       |> Map.put(:tools, Map.get(record, :catalog, []))
       |> Map.put(:owner_scope, "platform")
       |> Map.put(:can_edit, authorize(principal, owner, :write) == :ok)}
    else
      {:error, _reason} = error -> error
      _invalid -> {:error, :mcp_connection_not_found}
    end
  end

  def get(principal, tenant, id, options) when is_binary(tenant) do
    with :ok <- authorize(principal, tenant, :read),
         :ok <- owner_exists(tenant, options),
         :ok <- identity(id, 1),
         {:ok, repository} <- Repositories.fetch(options, :mcp_connection_repository),
         {:ok, record} <- effective_get(repository, tenant, id) do
      {:ok,
       record
       |> public()
       |> Map.put(:tools, Map.get(record, :catalog, []))
       |> Map.put(:owner_scope, owner_scope(record.tenant_key))
       |> Map.put(
         :can_edit,
         record.tenant_key == tenant and authorize(principal, tenant, :write) == :ok
       )}
    else
      {:error, _reason} = error -> error
      _invalid -> {:error, :mcp_connection_not_found}
    end
  end

  @doc "Public reconnect configuration for an explicitly selected revoked generation, without decryption."
  def get_retained(principal, owner, id, generation, options \\ []) do
    with :ok <- authorize(principal, owner, :write),
         :ok <- owner_exists(owner, options),
         :ok <- identity(id, generation),
         :ok <- refresh(principal, owner, options),
         {:ok, repository} <- Repositories.fetch(options, :mcp_connection_repository),
         {:ok, record} <- Repositories.call(repository, :get_retained, [owner, id]),
         :ok <- current(record, owner, id, generation),
         :ok <- revoked(record),
         :ok <- refresh(principal, owner, options) do
      {:ok,
       record
       |> public()
       |> Map.put(:owner_scope, owner_scope(record.tenant_key))
       |> Map.put(:can_edit, true)}
    end
  end

  def list(principal, owner, options \\ [])

  def list(principal, :platform = owner, options) do
    with :ok <- authorize(principal, owner, :read),
         :ok <- owner_exists(owner, options),
         {:ok, repository} <- Repositories.fetch(options, :mcp_connection_repository),
         {:ok, records} <- Repositories.call(repository, :list, [owner]) do
      if Enum.all?(records, &(&1.tenant_key == :platform)),
        do: {:ok, Enum.map(records, &effective_public(&1, owner, principal))},
        else: {:error, :mcp_connections_unavailable}
    end
  end

  def list(principal, tenant, options) when is_binary(tenant) do
    with :ok <- authorize(principal, tenant, :read),
         :ok <- owner_exists(tenant, options),
         {:ok, repository} <- Repositories.fetch(options, :mcp_connection_repository),
         {:ok, records} <- effective_list(repository, tenant) do
      if Enum.all?(records, &(&1.tenant_key == :platform or &1.tenant_key == tenant)),
        do: {:ok, Enum.map(records, &effective_public(&1, tenant, principal))},
        else: {:error, :mcp_connections_unavailable}
    end
  end

  def connect(principal, owner, input, options \\ []) do
    with :ok <- authorize(principal, owner, :write),
         :ok <- owner_exists(owner, options),
         :ok <- input(input),
         :ok <- Vxpipe.Calls.MCPPlatformListing.check(owner, input),
         {:ok, repository} <- Repositories.fetch(options, :mcp_connection_repository),
         {:ok, port} <- Repositories.fetch(options, :mcp_connection_probe),
         :ok <- refresh(principal, owner, options),
         {:ok, target} <-
           MCPConnectionTarget.resolve(port, repository, owner, input, {:check_target, 4}),
         :ok <- refresh(principal, owner, options),
         :ok <-
           MCPConnectionTarget.lookup(repository, owner, target, fn ->
             refresh(principal, owner, options)
           end),
         {:ok, checked} <- check_target(options, owner, input, target),
         :ok <- refresh(principal, owner, options),
         {:ok, record} <- create(repository, owner, checked) do
      project(record, owner, principal)
    end
  end

  defp check_target(options, owner, input, target) do
    with {:ok, checked} <- probe(options, :check_target, [owner, input, target]) do
      if MCPConnectionTarget.checked?(checked.connection, target),
        do: {:ok, checked},
        else: {:error, :mcp_connection_failed}
    end
  end

  defp create(repository, owner, checked) do
    case Repositories.call(repository, :create, [owner, checked.connection, checked.secrets]) do
      {:error, {:mcp_connection_exists, id}} -> existing_identity(repository, owner, id)
      result -> result
    end
  end

  defp existing_identity(repository, owner, id) do
    case Repositories.call(repository, :get_retained, [owner, id]) do
      {:ok,
       %{tenant_key: tenant_key, id: ^id, status: "revoked", generation: generation} = _record}
      when is_integer(generation) and generation > 0 and tenant_key == owner ->
        {:error, {:mcp_reconnect_required, %{id: id, generation: generation}}}

      {:ok, %{tenant_key: tenant_key, id: ^id, status: "connected"} = _record}
      when tenant_key == owner ->
        {:error, {:mcp_connection_exists, id}}

      {:error, _} = error ->
        error

      _ ->
        {:error, :mcp_connections_unavailable}
    end
  end

  def update(principal, owner, id, generation, input, options \\ []) do
    with :ok <- authorize(principal, owner, :write),
         :ok <- owner_exists(owner, options),
         :ok <- identity(id, generation),
         {:ok, repository} <- Repositories.fetch(options, :mcp_connection_repository),
         {:ok, saved} <- Repositories.call(repository, :get_retained, [owner, id]),
         :ok <- current(saved, owner, id, generation),
         :ok <- connected(saved),
         {:ok, input} <- saved_input(input, saved),
         {:ok, input} <- edit_input(input, saved, repository, owner, id),
         :ok <- input(input),
         {:ok, checked} <- check_saved(options, owner, input, saved),
         :ok <- refresh(principal, owner, options),
         {:ok, record} <-
           Repositories.call(repository, :replace, [
             owner,
             id,
             generation,
             checked.connection,
             checked.secrets
           ]) do
      if record.id == id,
        do: project(record, owner, principal),
        else: {:error, :mcp_connections_unavailable}
    end
  end

  def reconnect(principal, owner, id, generation, input, options \\ []) do
    with :ok <- authorize(principal, owner, :write),
         :ok <- owner_exists(owner, options),
         :ok <- identity(id, generation),
         {:ok, repository} <- Repositories.fetch(options, :mcp_connection_repository),
         {:ok, saved} <- Repositories.call(repository, :get_retained, [owner, id]),
         :ok <- current(saved, owner, id, generation),
         :ok <- revoked(saved),
         {:ok, input} <- saved_input(input, saved),
         :ok <- input(input),
         {:ok, checked} <- check_saved(options, owner, input, saved),
         :ok <- same_endpoint(saved, checked.connection),
         :ok <- refresh(principal, owner, options),
         {:ok, record} <-
           Repositories.call(repository, :replace, [
             owner,
             id,
             generation,
             checked.connection,
             checked.secrets
           ]) do
      if record.id == id,
        do: project(record, owner, principal),
        else: {:error, :mcp_connections_unavailable}
    end
  end

  defp connected(%{status: "connected"}), do: :ok
  defp connected(_), do: {:error, :mcp_connection_revoked}
  defp revoked(%{status: "revoked"}), do: :ok
  defp revoked(_), do: {:error, :mcp_reconnect_not_required}

  defp same_endpoint(saved, checked) do
    if saved.endpoint == checked.endpoint and saved.directory_id == checked.directory_id,
      do: :ok,
      else: {:error, :invalid_mcp_configuration}
  end

  def disconnect(principal, owner, id, generation, options \\ []) do
    with :ok <- authorize(principal, owner, :write),
         :ok <- owner_exists(owner, options),
         :ok <- identity(id, generation),
         :ok <- refresh(principal, owner, options),
         {:ok, repository} <- Repositories.fetch(options, :mcp_connection_repository),
         {:ok, saved} <- Repositories.call(repository, :get_retained, [owner, id]),
         :ok <- owner_match(saved, owner, id),
         {:ok, record} <- Repositories.call(repository, :revoke, [owner, id, generation]) do
      if record.id == id,
        do: project(record, owner, principal),
        else: {:error, :mcp_connections_unavailable}
    end
  end

  defp owner_match(%{id: id, tenant_key: owner}, owner, id), do: :ok
  defp owner_match(_, _, _), do: {:error, :not_found}

  def refresh_tools(principal, owner, id, generation, options \\ []) do
    with :ok <- authorize(principal, owner, :write),
         :ok <- owner_exists(owner, options),
         :ok <- identity(id, generation),
         {:ok, repository} <- Repositories.fetch(options, :mcp_connection_repository),
         {:ok, saved} <- exact_resolve(repository, owner, id),
         :ok <- current(saved, owner, id, generation),
         {:ok, input} <- refresh_input(saved, owner, id, generation, options),
         {:ok, checked} <- check(options, owner, input),
         :ok <- refresh(principal, owner, options),
         {:ok, record} <-
           Repositories.call(repository, :refresh_catalog, [
             owner,
             id,
             generation,
             %{
               refreshed_at: Map.get(saved.connection, :refreshed_at),
               refresh_scheduled_at: Map.get(saved.connection, :refresh_scheduled_at)
             },
             Map.take(checked.connection, [:server_name, :catalog])
           ]) do
      if record.id == id,
        do: project(record, owner, principal),
        else: {:error, :mcp_connections_unavailable}
    end
  end

  defp exact_resolve(repository, :platform = owner, id) do
    Repositories.call(repository, :resolve, [owner, id])
  end

  defp exact_resolve(repository, owner, id) when is_binary(owner) do
    {module, _} = repository

    if function_exported?(module, :resolve_effective, 3) do
      case Repositories.call(repository, :resolve_effective, [owner, id]) do
        {:ok, %ResolvedMCPConnection{connection: %{tenant_key: ^owner}} = resolved} ->
          {:ok, resolved}

        {:ok, %ResolvedMCPConnection{}} ->
          {:error, :not_found}

        {:error, _} = error ->
          error
      end
    else
      Repositories.call(repository, :resolve, [owner, id])
    end
  end

  defp refresh_input(
         %ResolvedMCPConnection{connection: %{auth_method: "oauth"}} = saved,
         owner,
         id,
         generation,
         options
       ) do
    with {:ok, current} <- MCPRuntimeCredentials.resolve(owner, id, generation, options) do
      {:ok,
       %{
         "endpoint" => saved.connection.endpoint,
         "auth_method" => "bearer",
         "credentials" => %{
           "token" => current.secrets["access_token"],
           "headers" => Map.get(saved.secrets, "headers", [])
         }
       }}
    end
  end

  defp refresh_input(saved, _, _, _, _) do
    {:ok,
     %{
       "endpoint" => saved.connection.endpoint,
       "auth_method" => saved.connection.auth_method,
       "credentials" => saved.secrets
     }}
  end

  defp current(%ResolvedMCPConnection{connection: connection}, owner, id, generation),
    do: current(connection, owner, id, generation)

  defp current(%{tenant_key: _, id: _, generation: _} = connection, owner, id, generation) do
    cond do
      connection.tenant_key != owner or connection.id != id ->
        {:error, :not_found}

      connection.generation != generation ->
        {:error, :stale_mcp_connection}

      true ->
        :ok
    end
  end

  defp current(_saved, _owner, _id, _generation), do: {:error, :not_found}

  defp saved_input(_input, %{directory_entry: %{}, auth_method: "oauth"}),
    do: {:error, :oauth_reconnect_required}

  defp saved_input(input, %{directory_entry: %{}} = saved) when is_map(input) do
    if Map.keys(input) -- ~w(endpoint auth_method credentials) == [],
      do:
        {:ok,
         Map.merge(input, %{"endpoint" => saved.endpoint, "auth_method" => saved.auth_method})},
      else: {:error, :invalid_mcp_configuration}
  end

  defp saved_input(%{"listing" => _}, _saved), do: {:error, :invalid_mcp_configuration}
  defp saved_input(%{"endpoint_choice" => _}, _saved), do: {:error, :invalid_mcp_configuration}
  defp saved_input(input, _saved), do: {:ok, input}

  defp edit_input(input, saved, repository, owner, id)
       when is_map(input) do
    cond do
      Map.has_key?(input, "credentials") ->
        {:ok, input}

      input["endpoint"] == saved.endpoint and input["auth_method"] == saved.auth_method ->
        with {:ok, resolved} <- Repositories.call(repository, :resolve, [owner, id]),
             :ok <- current(resolved, owner, id, saved.generation),
             do: {:ok, Map.put(input, "credentials", resolved.secrets)}

      true ->
        {:error, :invalid_mcp_configuration}
    end
  end

  defp edit_input(_input, _saved, _repository, _owner, _id),
    do: {:error, :invalid_mcp_configuration}

  defp owner_exists(:platform, _options), do: :ok

  defp owner_exists(tenant, options) when is_binary(tenant) do
    with {:ok, repository} <- Repositories.fetch(options, :credential_repository),
         {:ok, %Vxpipe.Calls.Tenant{key: ^tenant}} <-
           Repositories.call(repository, :fetch_tenant, [tenant]) do
      :ok
    else
      {:error, _reason} = error -> error
      _invalid -> {:error, :not_found}
    end
  end

  defp authorize(%Principal{credential_kind: :browser_session} = principal, :platform, access) do
    case access do
      :read -> UserAuthorization.authorize_installation(principal, "platform_services.read")
      :write -> UserAuthorization.authorize_installation(principal, "platform_services.write")
    end
  end

  defp authorize(%Principal{credential_kind: :browser_session} = principal, tenant, access)
       when is_binary(tenant) do
    with :ok <- ProviderAuth.tenant_key(tenant) do
      case access do
        :read -> UserAuthorization.authorize_tenant_service_read(principal, tenant)
        :write -> UserAuthorization.authorize_tenant_service_write(principal, tenant)
      end
    end
  end

  defp authorize(_principal, _owner, _access), do: {:error, :forbidden}

  defp refresh(original, owner, options) do
    case Keyword.get(options, :refresh_authority) do
      refresh when is_function(refresh, 0) ->
        case refresh.() do
          {:ok, %Principal{} = current} ->
            if current.user_public_id == original.user_public_id and
                 current.session_public_id == original.session_public_id,
               do: authorize(current, owner, :write),
               else: {:error, :forbidden}

          _unavailable ->
            {:error, :mcp_authority_unavailable}
        end

      _missing ->
        {:error, :mcp_authority_unavailable}
    end
  end

  defp input(%{"listing" => reference, "credentials" => credentials} = input)
       when is_map(reference) and is_map(credentials) do
    if Map.keys(input) -- ~w(listing endpoint_choice endpoint auth_method credentials) == [] and
         MCPDiscoveryProposal.valid_choice?(input) and
         byte_size(JSON.encode!(reference)) <= 8192 and
         byte_size(JSON.encode!(credentials)) <= 65_536,
       do: :ok,
       else: {:error, :invalid_mcp_configuration}
  rescue
    _ -> {:error, :invalid_mcp_configuration}
  end

  defp input(
         %{
           "endpoint" => endpoint,
           "auth_method" => "own_client",
           "revision" => revision,
           "credentials" => %{"grant_type" => "client_credentials"} = credentials
         } = input
       )
       when is_binary(endpoint) and byte_size(endpoint) in 1..2048 and
              is_binary(revision) and byte_size(revision) in 1..128 do
    if Map.keys(input) -- ~w(endpoint auth_method credentials revision issuer) == [] and
         byte_size(JSON.encode!(credentials)) <= 65_536,
       do: :ok,
       else: {:error, :invalid_mcp_configuration}
  rescue
    _ -> {:error, :invalid_mcp_configuration}
  end

  defp input(
         %{"endpoint" => endpoint, "auth_method" => method, "credentials" => credentials} = input
       )
       when is_binary(endpoint) and byte_size(endpoint) in 1..2048 and
              method in ~w(none bearer headers basic) and is_map(credentials) do
    if Map.keys(input) -- ~w(endpoint auth_method credentials) == [] and
         byte_size(JSON.encode!(credentials)) <= 65_536,
       do: :ok,
       else: {:error, :invalid_mcp_configuration}
  rescue
    _invalid -> {:error, :invalid_mcp_configuration}
  end

  defp input(_input), do: {:error, :invalid_mcp_configuration}

  defp identity(id, generation)
       when is_binary(id) and byte_size(id) in 1..128 and is_integer(generation) and
              generation > 0,
       do: :ok

  defp identity(_id, _generation), do: {:error, :invalid_mcp_connection}

  defp check(options, owner, %{"listing" => reference} = input) do
    with {:ok, checked} <- probe(options, :check, [owner, input]) do
      if matches_listing?(checked.connection, reference) and
           Map.get(input, "endpoint_choice", checked.connection.endpoint) ==
             checked.connection.endpoint,
         do: {:ok, checked},
         else: {:error, :mcp_connection_failed}
    end
  end

  defp check(options, owner, input) do
    probe(options, :check, [owner, input])
  end

  defp matches_listing?(
         %{
           directory_entry: %{
             "directory_id" => directory,
             "integration_id" => integration,
             "revision" => revision,
             "endpoint" => endpoint
           },
           endpoint: endpoint,
           directory_id: identity
         },
         %{
           "directory_id" => directory,
           "integration_id" => integration,
           "entry_revision" => revision
         }
       )
       when is_binary(directory) and is_binary(integration),
       do: identity == directory <> "/" <> integration

  defp matches_listing?(_connection, _reference), do: false

  defp check_saved(options, owner, input, %{directory_entry: %{} = entry} = saved) do
    with {:ok, checked} <- probe(options, :check_saved, [owner, input, entry]) do
      if Map.get(checked.connection, :directory_entry) == entry and
           Map.get(checked.connection, :endpoint) == saved.endpoint and
           Map.get(checked.connection, :directory_id) == saved.directory_id and
           Map.get(checked.connection, :auth_method) == saved.auth_method,
         do: {:ok, checked},
         else: {:error, :mcp_connection_failed}
    end
  end

  defp check_saved(options, owner, input, _saved), do: check(options, owner, input)

  defp probe(options, operation, arguments) do
    with {:ok, probe} <- Repositories.fetch(options, :mcp_connection_probe) do
      case Repositories.call(probe, operation, arguments) do
        {:ok, %ResolvedMCPConnection{connection: configuration, secrets: secrets} = result}
        when is_map(configuration) and is_map(secrets) ->
          {:ok, result}

        {:error, reason} when reason in @probe_errors ->
          {:error, reason}

        _failure ->
          {:error, :mcp_connection_failed}
      end
    end
  end

  defp effective_list({module, _} = repository, tenant) when is_binary(tenant) do
    if Code.ensure_loaded?(module) and function_exported?(module, :list_effective, 2) do
      Repositories.call(repository, :list_effective, [tenant])
    else
      Repositories.call(repository, :list, [tenant])
    end
  end

  defp effective_get(repository, tenant, id) when is_binary(tenant) do
    {module, _} = repository

    if Code.ensure_loaded?(module) and function_exported?(module, :list_effective, 2) do
      with {:ok, records} <- Repositories.call(repository, :list_effective, [tenant]) do
        case Enum.find(
               records,
               &(&1.id == id and (&1.tenant_key == :platform or &1.tenant_key == tenant))
             ) do
          %{status: "connected", tenant_key: ^tenant} ->
            Repositories.call(repository, :get, [tenant, id])

          %{status: "connected", tenant_key: :platform} = inherited ->
            {:ok, Map.delete(inherited, :oauth)}

          _ ->
            {:error, :mcp_connection_not_found}
        end
      end
    else
      case Repositories.call(repository, :get, [tenant, id]) do
        {:ok, %{id: ^id, tenant_key: ^tenant} = record} -> {:ok, record}
        {:error, _} = error -> error
        _ -> {:error, :mcp_connection_not_found}
      end
    end
  end

  defp project(%{tenant_key: owner} = record, owner, principal) do
    {:ok, effective_public(record, owner, principal)}
  end

  defp project(_record, _owner, _principal), do: {:error, :mcp_connections_unavailable}

  defp effective_public(record, requesting_owner, principal) do
    record
    |> public()
    |> Map.put(:owner_scope, owner_scope(record.tenant_key))
    |> Map.put(
      :can_edit,
      record.tenant_key == requesting_owner and
        authorize(principal, requesting_owner, :write) == :ok
    )
  end

  defp owner_scope(:platform), do: "platform"
  defp owner_scope(_tenant), do: "tenant"

  defp public(record),
    do:
      record
      |> Map.take(@public_fields)
      |> public_oauth(Map.get(record, :oauth))
      |> Map.put(:credential_fields, Vxpipe.Calls.MCPCredentialFields.public(record))
      |> Map.put(:tool_count, length(Map.get(record, :catalog, [])))
      |> Map.put(:owner_scope, owner_scope(Map.get(record, :tenant_key)))

  defp public_oauth(record, oauth) when is_map(oauth) do
    labels =
      for {key, choices} <- [
            {"registration_method", ~w(cimd dcr own_client)},
            {"grant_type", ~w(authorization_code client_credentials)},
            {"auth_method", ~w(none client_secret_basic client_secret_post private_key_jwt)}
          ],
          value = Map.get(oauth, key),
          value in choices,
          into: %{},
          do: {key, value}

    Map.put(record, :oauth, labels)
  end

  defp public_oauth(record, _), do: record
end
