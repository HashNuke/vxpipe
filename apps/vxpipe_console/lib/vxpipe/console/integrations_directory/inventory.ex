defmodule Vxpipe.Console.IntegrationsDirectory.Inventory do
  @moduledoc "Authorized local connection status joined to public integration listings."

  alias Vxpipe.Calls.UserAuthorization
  alias Vxpipe.Console.IntegrationsDirectory.{Cache, Listing, NativeCatalog, Request}

  @native_additions_0_1_0 ~w(assemblyai inworld jev minimax mistral sarvam soniox)

  @outages [
    :unavailable,
    :timeout,
    :rate_limited,
    :invalid_page,
    :invalid_response,
    :response_too_large,
    :unsupported_version,
    :invalid_version,
    :busy,
    :unexpected_status
  ]

  def list(principal, scope, params, options \\ []) do
    with {:ok, directory} <- local_directory(principal, scope, options),
         {:ok, mcps} <- local_mcps(principal, scope, options),
         {:ok, request} <-
           Request.build(:integrations, Map.put(params, "scope", public_scope(scope))) do
      bindings = Enum.map(directory.bindings, &binding_projection(&1, principal, scope))

      context = %{
        tenant: directory.tenant,
        connections: bindings,
        mcp_connections: mcps,
        installation_version: Request.installation_version(),
        can_connect_native: can_write_credentials?(principal, scope),
        can_connect_mcp: scope != :platform and can_write?(principal, scope)
      }

      hidden = Vxpipe.Calls.ProviderVisibility.hidden_ids()

      if request.params["category"] == "connected" do
        local =
          NativeCatalog.items(hidden)
          |> join(bindings, context.can_connect_native)
          |> Enum.filter(&(&1["connections"] != []))

        {:ok,
         Map.merge(context, %{
           directory_status: :local,
           local_items: local ++ Enum.map(mcps, &mcp_item/1),
           page: nil,
           fallback_items: []
         })}
      else
        browse(request.params, context, options, hidden)
      end
    end
  end

  defp local_directory(principal, scope, options) do
    case Vxpipe.Calls.list_operator_service_bindings(
           principal,
           scope,
           Keyword.get(options, :calls_options, [])
         ) do
      {:ok, directory} ->
        {:ok, directory}

      {:error, reason} when reason in [:forbidden, :tenant_not_found, :invalid_tenant_key] ->
        {:error, reason}

      {:error, _reason} ->
        {:error, :connection_status_unavailable}
    end
  end

  defp browse(params, context, options, hidden) do
    fetcher = Keyword.get(options, :fetcher, &Cache.fetch/2)

    case fetcher.(:integrations, params) do
      {:ok, %{body: page}} ->
        page =
          page
          |> platform_listings(params)
          |> visible_page(hidden)

        page =
          Map.update!(
            page,
            "items",
            &join(
              &1,
              context.connections,
              context.can_connect_native,
              context.mcp_connections,
              context.can_connect_mcp
            )
          )

        additions = installed_additions(page, params, context, hidden)
        first_page? = is_nil(get_in(page, ["pagination", "previous_cursor"]))

        {:ok,
         Map.merge(context, %{
           directory_status: :available,
           page: page,
           fallback_items: [],
           local_items: if(first_page?, do: additions, else: []),
           local_item_count: length(additions)
         })}

      {:error, reason} when reason in @outages ->
        items =
          NativeCatalog.items(hidden)
          |> join(context.connections, context.can_connect_native)
          |> Enum.concat(Enum.map(context.mcp_connections, &mcp_item/1))
          |> filter_fallback(params)

        {:ok,
         Map.merge(context, %{
           directory_status: :unavailable,
           directory_error: reason,
           page: nil,
           fallback_items: items,
           local_items: []
         })}

      {:error, _reason} = error ->
        error
    end
  end

  defp visible_page(page, []), do: page

  defp visible_page(page, hidden) do
    items = Enum.reject(page["items"], &(get_in(&1, ["connection", "provider_id"]) in hidden))

    case page["pagination"] do
      %{"previous_cursor" => nil, "next_cursor" => nil} = pagination ->
        count = length(items)
        indices = %{"total_items" => count, "start_index" => min(1, count), "end_index" => count}
        %{page | "items" => items, "pagination" => Map.merge(pagination, indices)}

      _ ->
        %{page | "items" => items}
    end
  end

  # The published 0.1.0 directory manifest predates these providers. Keep installed
  # additions outside the public page so its cursors still describe the upstream data.
  defp installed_additions(_page, %{"category" => category}, _context, _hidden)
       when category != "ai",
       do: []

  defp installed_additions(page, params, %{installation_version: "0.1.0"} = context, hidden) do
    published = MapSet.new(page["items"], &get_in(&1, ["connection", "provider_id"]))

    NativeCatalog.items(hidden)
    |> Enum.filter(fn item ->
      provider = get_in(item, ["connection", "provider_id"])
      provider in @native_additions_0_1_0 and not MapSet.member?(published, provider)
    end)
    |> filter_fallback(params)
    |> join(context.connections, context.can_connect_native)
  end

  defp installed_additions(_page, _params, _context, _hidden), do: []

  # Platform scope is custom endpoints only. Listed recipe actions stay disabled
  # (can_connect_mcp false) and no tenant listing reference is attached, while
  # the custom connection form remains available through canManageMcps.
  defp platform_listings(page, %{"scope" => "platform"}), do: page

  defp platform_listings(page, params), do: listing_references(page, params)

  defp listing_references(page, params) do
    Map.update!(page, "items", fn items ->
      Enum.map(items, fn
        %{"connection" => %{"endpoint" => %{"type" => "custom"}}} = item ->
          item

        %{"kind" => "mcp"} = item ->
          Map.put(item, "listing", Listing.reference(page, item, params))

        item ->
          item
      end)
    end)
  end

  defp join(items, bindings, can_connect, mcps \\ [], can_connect_mcp \\ false) do
    Enum.map(items, fn item ->
      connections =
        case item do
          %{"kind" => "provider", "connection" => %{"provider_id" => provider}} ->
            Enum.filter(bindings, &(&1.provider == provider))

          _mcp ->
            []
        end

      matched_mcps = matching_mcps(item, mcps)

      connect? =
        case item["kind"] do
          "provider" ->
            connections == [] and can_connect and item["availability"] != "retired"

          "mcp" ->
            can_connect_mcp and destination_available?(item, matched_mcps) and
              item["availability"] in ~w(available preview) and
              supported_recipe?(item["connection"])

          _ ->
            false
        end

      item
      |> Map.put("capabilities", native_capabilities(item))
      |> Map.put("connections", connections)
      |> Map.put("mcp_connections", matched_mcps)
      |> Map.put("can_connect", connect?)
    end)
  end

  defp supported_recipe?(%{"endpoint" => %{"type" => "custom"}}), do: true

  defp supported_recipe?(%{"authentication" => %{"type" => type}})
       when type in ~w(none bearer basic),
       do: true

  defp supported_recipe?(%{"authentication" => %{"type" => "api_key", "header_name" => name}}) do
    match?(
      {:ok, _},
      Vxpipe.MCP.Authentication.headers(type: :custom_headers, headers: [{name, "validation"}])
    )
  end

  defp supported_recipe?(%{"authentication" => %{"type" => "oauth2", "registration" => method}})
       when method in ~w(discover cimd dcr preregistered),
       do: true

  defp supported_recipe?(_), do: false

  defp native_capabilities(%{"kind" => "provider", "connection" => %{"provider_id" => id}}),
    do: NativeCatalog.capabilities(id)

  defp native_capabilities(_item), do: []

  defp local_mcps(principal, scope, options) do
    loader = Keyword.get(options, :mcp_loader, &Vxpipe.Calls.MCPConnections.list/3)

    case loader.(principal, scope, Keyword.get(options, :calls_options, [])) do
      {:ok, records} ->
        {:ok, Enum.map(records, &with_mcp_edit(&1, principal, scope))}

      {:error, _reason} ->
        {:error, :connection_status_unavailable}
    end
  end

  # Database-backed rows already carry per-row editability (inherited platform
  # rows are read-only). Preserve an explicit denial and force inherited rows
  # read-only so a tenant write grant never escalates them.
  defp with_mcp_edit(%{can_edit: false} = record, _principal, _scope), do: record

  defp with_mcp_edit(record, principal, scope) when is_map(record) do
    if Map.get(record, :tenant_key, scope) != scope do
      Map.put(record, :can_edit, false)
    else
      Map.put(record, :can_edit, can_write?(principal, scope))
    end
  end

  defp mcp_item(record) do
    %{
      "id" => "mcp-" <> record.id,
      "kind" => "mcp",
      "name" => record.server_name,
      "summary" => "",
      "category_ids" => [],
      "connection" => %{"endpoint" => record.endpoint},
      "connections" => [],
      "mcp_connections" => [record],
      "can_connect" => false
    }
  end

  # A tenant may override an inherited endpoint. Only tenant-owned accounts
  # occupy a choice, and a listed account occupies the entire provider.
  defp destination_available?(
         %{"connection" => %{"endpoint" => %{"type" => "select", "options" => options}}} = item,
         records
       ) do
    owned = Enum.reject(records, &(Map.get(&1, :tenant_key) == :platform))

    not Enum.any?(owned, &matches_directory?(&1, item)) and
      Enum.any?(options, fn option ->
        not Enum.any?(owned, &same_endpoint?(&1.endpoint, option["value"]))
      end)
  end

  defp destination_available?(_, records), do: records == []

  defp matches_endpoint?(%{"type" => "select", "options" => options}, url),
    do: Enum.any?(options, &same_endpoint?(url, &1["value"]))

  defp matches_endpoint?(endpoint, url), do: is_binary(endpoint) and same_endpoint?(url, endpoint)

  defp matching_mcps(
         %{"kind" => "mcp", "connection" => %{"endpoint" => endpoint}} = item,
         records
       ) do
    Enum.filter(records, fn record ->
      matches_directory?(record, item) or
        matches_endpoint?(endpoint, record.endpoint)
    end)
  end

  defp matching_mcps(_item, _records), do: []

  defp matches_directory?(
         record,
         %{"listing" => %{"directory_id" => directory, "integration_id" => integration}}
       ),
       do: Map.get(record, :directory_id) == directory <> "/" <> integration

  defp matches_directory?(_record, _item), do: false

  defp same_endpoint?(left, right) do
    case {Vxpipe.MCP.StaticConfiguration.endpoint(left),
          Vxpipe.MCP.StaticConfiguration.endpoint(right)} do
      {{:ok, endpoint}, {:ok, endpoint}} -> true
      _invalid -> false
    end
  end

  defp filter_fallback(items, params) do
    query = params |> Map.get("q", "") |> String.downcase()
    category = params["category"]

    Enum.filter(items, fn item ->
      (category not in ["ai", "telephony"] or category in item["category_ids"]) and
        String.contains?(String.downcase(item["name"] <> " " <> item["summary"]), query)
    end)
  end

  defp binding_projection(binding, principal, scope) do
    owner = if binding.source == :platform, do: :platform, else: scope

    binding
    |> Map.take([
      :provider,
      :name,
      :status,
      :source,
      :credential_id,
      :saved_fields,
      :settings,
      :secret_hints,
      :last_validated_at
    ])
    |> Map.put(:can_edit, can_write_credentials?(principal, owner))
  end

  defp can_write_credentials?(principal, scope),
    do: UserAuthorization.authorize_credential_write(principal, scope) == :ok

  defp can_write?(principal, :platform),
    do: UserAuthorization.authorize_installation(principal, "platform_services.write") == :ok

  defp can_write?(principal, scope),
    do: UserAuthorization.authorize_tenant_service_write(principal, scope) == :ok

  defp public_scope(:platform), do: "platform"
  defp public_scope(_tenant), do: "tenant"
end
