defmodule Vxpipe.Persistence.MCP.ConnectionStore do
  @moduledoc "Tenant- or platform-owned MCP records. Callers authorize and validate discovery before writes."
  @behaviour Vxpipe.Calls.MCPConnectionRepository
  import Ecto.Query
  alias Vxpipe.Persistence.{CredentialKeyring, ProviderCredentialScope}
  alias Vxpipe.Persistence.MCP.{DirectoryEntry, PlatformOwner, RepositoryBoundary, SecretCipher}
  alias Vxpipe.Persistence.Schema.MCPConnection

  @private [log: false, telemetry_event: nil]
  @configuration [
    :endpoint,
    :endpoint_identity,
    :directory_id,
    :directory_entry,
    :server_name,
    :auth_method
  ]

  @impl true
  def create(context, tenant, attributes, secrets)
      when is_binary(tenant) or tenant == :platform do
    transaction(context, fn repo ->
      owner = owner!(repo, tenant)
      reject_duplicate!(repo, owner, attributes, nil)
      record = %MCPConnection{public_id: Ecto.UUID.generate(), tenant_id: owner.id, generation: 1}
      save!(repo, context, record, owner.key, Map.put(attributes, :generation, 1), secrets)
    end)
  end

  def create(_context, _tenant, _attributes, _secrets), do: {:error, :invalid_tenant_key}

  @impl true
  def create_oauth(context, tenant, id, %{auth_method: "oauth"} = attributes, secrets)
      when (is_binary(tenant) or tenant == :platform) and is_map(secrets) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        transaction(context, fn repo ->
          owner = owner!(repo, tenant)
          reject_duplicate!(repo, owner, attributes, nil)
          record = %MCPConnection{public_id: id, tenant_id: owner.id, generation: 1}
          save!(repo, context, record, owner.key, Map.put(attributes, :generation, 1), secrets)
        end)

      _ ->
        {:error, :invalid_oauth_connection}
    end
  end

  def create_oauth(_context, _tenant, _id, _attributes, _secrets),
    do: {:error, :invalid_oauth_connection}

  @impl true
  def list(context, tenant) when is_binary(tenant) or tenant == :platform do
    transaction(context, fn repo ->
      repo.all(owner_list_query(tenant), @private) |> Enum.map(&metadata(&1, tenant))
    end)
  end

  def list(_context, _tenant), do: {:error, :invalid_tenant_key}

  @doc """
  Connected tenant-over-platform view for one tenant key.

  Rows sharing a normalized endpoint (`endpoint_identity`) resolve to the tenant
  row. Surviving platform rows keep their actual `:platform` owner in
  `.tenant_key`; tenant rows keep the binary tenant key.
  """
  @impl true
  def list_effective(context, tenant) when is_binary(tenant) do
    transaction(context, fn repo ->
      unwrap!(repo, ProviderCredentialScope.owner(repo, tenant, "FOR SHARE"))

      repo.all(from(c in effective_query(tenant), order_by: c.id), @private)
      |> Enum.map(fn record ->
        metadata(record, if(is_nil(record.tenant_id), do: :platform, else: tenant))
      end)
    end)
  end

  def list_effective(_context, _tenant), do: {:error, :invalid_tenant_key}

  @impl true
  def get(context, tenant, id) when is_binary(tenant) or tenant == :platform do
    transaction(context, fn repo ->
      record = fetch!(repo, tenant, id)
      if record.status == "revoked", do: repo.rollback(:mcp_connection_not_found)
      public = metadata(record, tenant)

      if record.auth_method == "oauth" or is_nil(record.credential_fields) do
        credential_details(public, context, record, tenant)
      else
        public
      end
    end)
  end

  def get(_context, _tenant, _id), do: {:error, :invalid_tenant_key}

  @impl true
  def get_retained(context, tenant, id) when is_binary(tenant) or tenant == :platform do
    transaction(context, fn repo -> repo |> fetch!(tenant, id) |> metadata(tenant) end)
  end

  def get_retained(_context, _tenant, _id), do: {:error, :invalid_tenant_key}

  @impl true
  def find_identity(context, tenant, %{endpoint_identity: endpoint} = identity)
      when (is_binary(tenant) or tenant == :platform) and is_binary(endpoint) do
    transaction(context, fn repo ->
      case repo.one(find_identity_query(tenant, identity), @private) do
        nil -> nil
        record -> metadata(record, tenant)
      end
    end)
  end

  def find_identity(_context, _tenant, _identity), do: {:error, :invalid_tenant_key}

  @impl true
  def resolve(context, tenant, id) when is_binary(tenant) or tenant == :platform do
    transaction(context, fn repo ->
      record = fetch!(repo, tenant, id)
      if record.status == "revoked", do: repo.rollback(:mcp_connection_revoked)

      secrets =
        unwrap!(
          repo,
          SecretCipher.decrypt(
            Keyword.get(context, :keyring),
            identity(record, tenant),
            record.encryption_key_id,
            record.encrypted_payload
          )
        )

      %Vxpipe.Calls.ResolvedMCPConnection{connection: metadata(record, tenant), secrets: secrets}
    end)
  end

  def resolve(_context, _tenant, _id), do: {:error, :invalid_tenant_key}

  @doc """
  Resolves the exact effective connection for one tenant key.

  Tenant rows resolve under the binary tenant key. Unshadowed platform rows
  resolve under `:platform`. Shadowed platform rows and foreign tenant rows are
  rejected as `:mcp_connection_not_found`, mirroring exact-owner isolation.
  """
  @impl true
  def resolve_effective(context, tenant, id) when is_binary(tenant) do
    transaction(context, fn repo ->
      unwrap!(repo, ProviderCredentialScope.owner(repo, tenant, "FOR SHARE"))

      case Ecto.UUID.cast(id) do
        {:ok, cast} ->
          case effective_record(repo, tenant, cast) do
            {:tenant, record} -> resolve_owned!(context, repo, record, tenant)
            {:platform, record} -> resolve_owned!(context, repo, record, :platform)
            :shadowed -> repo.rollback(:mcp_connection_not_found)
            :missing -> repo.rollback(:mcp_connection_not_found)
            :revoked -> repo.rollback(:mcp_connection_revoked)
          end

        :error ->
          repo.rollback(:mcp_connection_not_found)
      end
    end)
  end

  def resolve_effective(_context, _tenant, _id), do: {:error, :invalid_tenant_key}

  @impl true
  @doc "Checks a pinned effective connection without loading credentials or a catalog."
  def authorize_effective(context, tenant, id, generation)
      when is_binary(tenant) and is_integer(generation) and generation > 0 do
    with {:ok, uuid} <- Ecto.UUID.cast(id),
         {:ok, true} <-
           transaction(context, fn repo ->
             query =
               from(c in effective_query(tenant),
                 where: c.public_id == ^uuid and c.generation == ^generation
               )

             repo.exists?(query, @private)
           end) do
      :ok
    else
      _ -> {:error, :mcp_connection_not_found}
    end
  end

  def authorize_effective(_, _, _, _), do: {:error, :mcp_connection_not_found}

  defp effective_query(tenant) do
    override =
      from(o in MCPConnection,
        where: o.tenant_id == parent_as(:consumer).id and o.status == "connected",
        where: o.endpoint_identity == parent_as(:candidate).endpoint_identity
      )

    from(c in MCPConnection,
      as: :candidate,
      join: t in Vxpipe.Persistence.Schema.Tenant,
      as: :consumer,
      on: t.key == ^tenant,
      where: c.status == "connected",
      where: c.tenant_id == t.id or (is_nil(c.tenant_id) and not exists(subquery(override)))
    )
  end

  @impl true
  def replace(context, tenant, id, generation, attributes, secrets)
      when is_binary(tenant) or tenant == :platform do
    transaction(context, fn repo ->
      owner = owner!(repo, tenant)
      record = current!(repo, tenant, id, generation)
      reject_duplicate!(repo, owner, attributes, id)

      save!(
        repo,
        context,
        record,
        owner.key,
        Map.put(attributes, :generation, record.generation + 1),
        secrets
      )
    end)
  end

  def replace(_context, _tenant, _id, _generation, _attributes, _secrets),
    do: {:error, :invalid_tenant_key}

  @impl true
  def revoke(context, tenant, id, generation) when is_binary(tenant) or tenant == :platform do
    transaction(context, fn repo ->
      _owner = owner!(repo, tenant)
      record = current!(repo, tenant, id, generation)

      record
      |> Ecto.Changeset.change(
        status: "revoked",
        generation: record.generation + 1,
        credential_fields: [],
        encrypted_payload: nil,
        encryption_key_id: nil,
        catalog: %{"tools" => []}
      )
      |> repo.update(@private)
      |> then(&unwrap!(repo, &1))
      |> metadata(tenant)
    end)
  end

  def revoke(_context, _tenant, _id, _generation), do: {:error, :invalid_tenant_key}

  @impl true
  def refresh_catalog(
        context,
        tenant,
        id,
        generation,
        %{refreshed_at: refreshed_at, refresh_scheduled_at: scheduled_at},
        %{server_name: name, catalog: catalog} = attributes
      )
      when is_binary(tenant) or tenant == :platform do
    transaction(context, fn repo ->
      record = current!(repo, tenant, id, generation)
      if record.status != "connected", do: repo.rollback(:mcp_connection_not_found)

      if record.refreshed_at != refreshed_at or record.refresh_scheduled_at != scheduled_at,
        do: repo.rollback(:stale_mcp_catalog)

      if Map.keys(attributes) -- [:server_name, :catalog] != [],
        do: repo.rollback(:invalid_mcp_configuration)

      if not is_list(catalog) or byte_size(JSON.encode!(catalog)) > 1_048_576,
        do: repo.rollback(:invalid_mcp_catalog)

      record
      |> MCPConnection.changeset(%{
        server_name: DirectoryEntry.name(record.directory_entry, name),
        catalog: %{"tools" => catalog},
        refreshed_at: next_freshness(context, record.refreshed_at)
      })
      |> repo.update(@private)
      |> then(&unwrap!(repo, &1))
      |> metadata(tenant)
    end)
  end

  def refresh_catalog(_, _, _, _, _, _), do: {:error, :invalid_mcp_configuration}

  @doc false
  def catalog_time(context) do
    case Keyword.fetch(context, :now) do
      {:ok, clock} ->
        clock.()

      :error ->
        repo = Keyword.fetch!(context, :repo)
        %{rows: [[now]]} = repo.query!("SELECT clock_timestamp()", [], @private)
        now
    end
  end

  defp next_freshness(context, previous) do
    now = catalog_time(context)

    if previous && DateTime.compare(now, previous) != :gt,
      do: DateTime.add(previous, 1, :microsecond),
      else: now
  end

  def reencrypt(context, size) when is_integer(size) and size in 1..500 do
    transaction(context, fn repo ->
      {current, _key} =
        case CredentialKeyring.current(Keyword.get(context, :keyring)) do
          {:ok, id, key} -> {id, key}
          {:error, reason} -> repo.rollback(reason)
        end

      query =
        from(c in MCPConnection,
          left_join: t in assoc(c, :tenant),
          where: c.status == "connected" and c.encryption_key_id != ^current,
          order_by: c.id,
          limit: ^size,
          select: {c, t.key},
          lock: fragment("FOR UPDATE OF ? SKIP LOCKED", c)
        )

      rows = repo.all(query, @private)

      Enum.each(rows, fn {record, tenant} ->
        owner_key = if is_nil(record.tenant_id), do: :platform, else: tenant
        binding = identity(record, owner_key)
        keyring = Keyword.get(context, :keyring)

        payload =
          unwrap!(
            repo,
            SecretCipher.decrypt(
              keyring,
              binding,
              record.encryption_key_id,
              record.encrypted_payload
            )
          )

        {key_id, encrypted} = encrypt!(repo, keyring, binding, payload)

        unwrap!(
          repo,
          repo.update(
            Ecto.Changeset.change(record,
              encryption_key_id: key_id,
              encrypted_payload: encrypted
            ),
            @private
          )
        )
      end)

      remaining =
        repo.all(
          from(c in MCPConnection,
            where: c.status == "connected" and c.encryption_key_id != ^current,
            group_by: c.encryption_key_id,
            select: {c.encryption_key_id, count(c.id)}
          ),
          @private
        )

      %{processed: length(rows), current_key_id: current, remaining_by_key: Map.new(remaining)}
    end)
  end

  def reencrypt(_context, _size), do: {:error, :invalid_reencryption_batch_size}

  @doc """
  Read-only inventory of stored custom headers for the House migration preflight.

  Scans connections in bounded ID batches without decrypting values into output.
  Output contains only public connection IDs, lowercased header names and safe
  reasons; never values, endpoints, tenant keys, secrets or paths.
  """
  def header_compatibility(context, cursor, batch_size \\ 100)

  def header_compatibility(context, cursor, batch_size)
      when is_list(context) and is_integer(cursor) and cursor >= 0 and is_integer(batch_size) and
             batch_size in 1..500 do
    transaction(context, fn repo ->
      query =
        from(c in MCPConnection,
          left_join: t in assoc(c, :tenant),
          where: c.status == "connected" and c.id > ^cursor,
          order_by: c.id,
          limit: ^batch_size,
          select:
            {struct(c, [
               :id,
               :tenant_id,
               :public_id,
               :generation,
               :auth_method,
               :encryption_key_id,
               :encrypted_payload
             ]), t.key}
        )

      rows = repo.all(query, @private)
      keyring = Keyword.get(context, :keyring)

      findings =
        for {record, tenant} <- rows,
            owner_key = if(is_nil(record.tenant_id), do: :platform, else: tenant),
            fields = stored_header_fields(record, owner_key, keyring),
            fields != [],
            do: %{connection_id: record.public_id, fields: fields}

      next =
        case List.last(rows) do
          nil -> nil
          {record, _tenant} -> record.id
        end

      %{checked: length(rows), findings: findings, next: next}
    end)
  end

  def header_compatibility(_, _, _), do: {:error, :invalid_header_inventory}

  defp stored_header_fields(record, owner_key, keyring) do
    case SecretCipher.decrypt(
           keyring,
           identity(record, owner_key),
           record.encryption_key_id,
           record.encrypted_payload
         ) do
      {:ok, payload} ->
        Vxpipe.MCP.Authentication.stored_header_issues(Map.get(payload, "headers", []))

      {:error, _reason} ->
        [%{reason: :unreadable}]
    end
  end

  defp save!(repo, context, record, owner_key, attributes, secrets) do
    attributes = unwrap!(repo, DirectoryEntry.bind(attributes, record.directory_entry))
    catalog = Map.get(attributes, :catalog, [])

    if not is_list(catalog) or byte_size(JSON.encode!(catalog)) > 1_048_576,
      do: repo.rollback(:invalid_mcp_catalog)

    changes =
      Map.take(attributes, @configuration)
      |> Map.merge(%{
        status: "connected",
        catalog: %{"tools" => catalog},
        refreshed_at: next_freshness(context, record.refreshed_at),
        refresh_scheduled_at: nil,
        generation: Map.get(attributes, :generation, record.generation)
      })

    draft = struct(record, changes)

    {key_id, encrypted} =
      encrypt!(repo, Keyword.get(context, :keyring), identity(draft, owner_key), secrets)

    values =
      Map.merge(changes, %{
        credential_fields:
          Vxpipe.Calls.MCPCredentialFields.from_secrets(draft.auth_method, secrets),
        generation: draft.generation,
        encryption_key_id: key_id,
        encrypted_payload: encrypted
      })

    changeset = MCPConnection.changeset(record, values)

    stored =
      if Ecto.get_meta(record, :state) == :built,
        do: repo.insert(changeset, @private),
        else: repo.update(changeset, @private)

    metadata(unwrap!(repo, stored), owner_key)
  end

  defp encrypt!(repo, keyring, identity, secrets) do
    case SecretCipher.encrypt(keyring, identity, secrets) do
      {:ok, id, encrypted} -> {id, encrypted}
      {:error, reason} -> repo.rollback(reason)
    end
  end

  defp owner!(repo, :platform), do: PlatformOwner.lock(repo)

  defp owner!(repo, tenant),
    do: unwrap!(repo, ProviderCredentialScope.owner(repo, tenant, "FOR UPDATE"))

  defp owner_list_query(:platform) do
    from(c in MCPConnection,
      where: is_nil(c.tenant_id) and c.status == "connected",
      order_by: c.id
    )
  end

  defp owner_list_query(tenant) do
    from(c in MCPConnection,
      join: t in assoc(c, :tenant),
      where: t.key == ^tenant and c.status == "connected",
      order_by: c.id
    )
  end

  defp fetch!(repo, :platform, id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        repo.one(
          from(c in MCPConnection,
            where: is_nil(c.tenant_id) and c.public_id == ^id,
            lock: fragment("FOR UPDATE OF ?", c)
          ),
          @private
        ) || repo.rollback(:mcp_connection_not_found)

      :error ->
        repo.rollback(:mcp_connection_not_found)
    end
  end

  defp fetch!(repo, tenant, id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        repo.one(
          from(c in MCPConnection,
            join: t in assoc(c, :tenant),
            where: t.key == ^tenant and c.public_id == ^id,
            lock: fragment("FOR UPDATE OF ?", c)
          ),
          @private
        ) || repo.rollback(:mcp_connection_not_found)

      :error ->
        repo.rollback(:mcp_connection_not_found)
    end
  end

  defp current!(repo, tenant, id, generation) do
    record = fetch!(repo, tenant, id)
    if record.generation != generation, do: repo.rollback(:stale_mcp_connection)
    record
  end

  defp effective_record(repo, tenant, cast) do
    tenant_record =
      repo.one(
        from(c in MCPConnection,
          join: t in assoc(c, :tenant),
          where: t.key == ^tenant and c.public_id == ^cast,
          lock: fragment("FOR UPDATE OF ?", c)
        ),
        @private
      )

    platform_record =
      if is_nil(tenant_record) do
        repo.one(
          from(c in MCPConnection,
            where: is_nil(c.tenant_id) and c.public_id == ^cast,
            lock: fragment("FOR UPDATE OF ?", c)
          ),
          @private
        )
      end

    cond do
      not is_nil(tenant_record) and tenant_record.status == "revoked" -> :revoked
      not is_nil(tenant_record) -> {:tenant, tenant_record}
      not is_nil(platform_record) and platform_record.status == "revoked" -> :revoked
      not is_nil(platform_record) and shadowed?(repo, tenant, platform_record) -> :shadowed
      not is_nil(platform_record) -> {:platform, platform_record}
      true -> :missing
    end
  end

  defp resolve_owned!(context, repo, record, owner_key) do
    if record.status == "revoked", do: repo.rollback(:mcp_connection_revoked)

    secrets =
      unwrap!(
        repo,
        SecretCipher.decrypt(
          Keyword.get(context, :keyring),
          identity(record, owner_key),
          record.encryption_key_id,
          record.encrypted_payload
        )
      )

    %Vxpipe.Calls.ResolvedMCPConnection{connection: metadata(record, owner_key), secrets: secrets}
  end

  defp shadowed?(repo, tenant, platform_record) do
    repo.exists?(
      from(c in MCPConnection,
        join: t in assoc(c, :tenant),
        where:
          t.key == ^tenant and c.status == "connected" and
            c.endpoint_identity == ^platform_record.endpoint_identity
      ),
      @private
    )
  end

  defp reject_duplicate!(repo, %{scope: "platform"}, attributes, except) do
    query = from(c in MCPConnection, where: is_nil(c.tenant_id))
    query = if except, do: from(c in query, where: c.public_id != ^except), else: query

    case repo.one(identity_query(query, attributes), @private) do
      nil -> :ok
      record -> repo.rollback({:mcp_connection_exists, record.public_id})
    end
  end

  defp reject_duplicate!(repo, %{id: tenant_id}, attributes, except) do
    query = from(c in MCPConnection, where: c.tenant_id == ^tenant_id)
    query = if except, do: from(c in query, where: c.public_id != ^except), else: query

    case repo.one(identity_query(query, attributes), @private) do
      nil -> :ok
      record -> repo.rollback({:mcp_connection_exists, record.public_id})
    end
  end

  defp find_identity_query(:platform, attributes) do
    identity_query(from(c in MCPConnection, where: is_nil(c.tenant_id)), attributes)
  end

  defp find_identity_query(tenant, attributes) when is_binary(tenant) do
    query =
      from(c in MCPConnection,
        join: t in assoc(c, :tenant),
        where: t.key == ^tenant
      )

    identity_query(query, attributes)
  end

  defp identity_query(query, attributes) do
    endpoint = Map.fetch!(attributes, :endpoint_identity)
    directory = Map.get(attributes, :directory_id)

    query =
      if directory,
        do:
          from(c in query,
            where: c.endpoint_identity == ^endpoint or c.directory_id == ^directory
          ),
        else: from(c in query, where: c.endpoint_identity == ^endpoint)

    from(c in query, order_by: c.id, limit: 1)
  end

  @doc false
  def identity(record, owner_key),
    do: %{
      tenant_key: owner_key,
      connection_id: record.public_id,
      generation: record.generation,
      auth_method: record.auth_method,
      purpose: "connection"
    }

  defp metadata(record, owner_key) do
    %{
      id: record.public_id,
      tenant_key: owner_key,
      endpoint: record.endpoint,
      endpoint_identity: record.endpoint_identity,
      directory_id: record.directory_id,
      directory_entry: record.directory_entry,
      server_name: record.server_name,
      auth_method: record.auth_method,
      credential_fields: record.credential_fields,
      generation: record.generation,
      status: record.status,
      catalog: Map.fetch!(record.catalog, "tools"),
      refreshed_at: record.refreshed_at,
      refresh_scheduled_at: record.refresh_scheduled_at,
      namespace: "mcp_" <> String.replace(record.public_id, "-", "")
    }
  end

  defp credential_details(public, context, record, owner_key) do
    case SecretCipher.decrypt(
           Keyword.get(context, :keyring),
           identity(record, owner_key),
           record.encryption_key_id,
           record.encrypted_payload
         ) do
      {:ok, secrets} ->
        fields =
          record.credential_fields ||
            Vxpipe.Calls.MCPCredentialFields.from_secrets(record.auth_method, secrets)

        details = Map.put(public, :credential_fields, fields)

        if record.auth_method == "oauth",
          do: Map.put(details, :oauth, oauth_labels(secrets)),
          else: details

      _ ->
        public
    end
  end

  defp oauth_labels(secrets) do
    with registration when registration in ~w(cimd dcr own_client) <-
           secrets["registration_method"],
         grant when grant in ~w(authorization_code client_credentials) <-
           Map.get(secrets, "grant_type", "authorization_code"),
         method when method in ~w(none client_secret_basic client_secret_post private_key_jwt) <-
           secrets["auth_method"] do
      %{"registration_method" => registration, "grant_type" => grant, "auth_method" => method}
    else
      _ -> nil
    end
  end

  defp unwrap!(_repo, {:ok, result}), do: result
  defp unwrap!(repo, {:error, %Ecto.Changeset{}}), do: repo.rollback(:invalid_mcp_connection)
  defp unwrap!(repo, {:error, reason}), do: repo.rollback(reason)

  defp transaction(context, operation) do
    RepositoryBoundary.call(
      fn ->
        repo = Keyword.fetch!(context, :repo)
        repo.transaction(fn -> operation.(repo) end, @private)
      end,
      :mcp_connections_unavailable
    )
  end
end
