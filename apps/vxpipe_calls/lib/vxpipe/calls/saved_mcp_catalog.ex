defmodule Vxpipe.Calls.SavedMCPCatalog do
  @moduledoc "Secret-free cached tool choices from effective tenant connections (platform inherited, tenant override wins)."
  alias Vxpipe.Calls.{Repositories, SavedMCPToolNames}

  def names(tenant, options) do
    {:ok, labels} = labels(tenant, options)
    {:ok, labels |> Map.keys() |> Enum.sort()}
  end

  def labels(tenant, options) do
    case records(tenant, options) do
      {:ok, records} -> {:ok, Map.new(records, &{&1.id, Map.get(&1, :server_name) || &1.id})}
      {:error, _} -> {:ok, %{}}
    end
  end

  def tools(tenant, options) do
    with {:ok, records} <- records(tenant, options) do
      {:ok, from_records(records)}
    end
  end

  def authoring_tools(actor, tenant, options) do
    with :ok <- Vxpipe.Calls.FlowAuthorization.authorize(actor, :read, tenant),
         {:ok, records} <- records(tenant, options) do
      visible =
        Enum.filter(records, fn record ->
          source = if record.tenant_key == :platform, do: :platform, else: :tenant
          Vxpipe.Calls.ServiceCatalog.visible?(actor, %{source: source})
        end)

      {:ok, from_records(visible)}
    end
  end

  defp from_records(records) do
    names = SavedMCPToolNames.from_records(records)

    records |> Enum.flat_map(&record_tools(&1, names)) |> Enum.sort_by(&{&1.integration, &1.tool})
  end

  @doc false
  def records(tenant, options) when is_binary(tenant) do
    with {:ok, repository} <- Repositories.fetch(options, :mcp_connection_repository),
         {:ok, records} when is_list(records) <- effective_list(repository, tenant),
         true <- Enum.all?(records, &valid_record?(&1, tenant)) do
      {:ok, records}
    else
      _ -> {:error, :mcp_catalog_unavailable}
    end
  rescue
    _ -> {:error, :mcp_catalog_unavailable}
  catch
    :exit, _ -> {:error, :mcp_catalog_unavailable}
  end

  defp effective_list({module, _} = repository, tenant) do
    if Code.ensure_loaded?(module) and function_exported?(module, :list_effective, 2) do
      Repositories.call(repository, :list_effective, [tenant])
    else
      Repositories.call(repository, :list, [tenant])
    end
  end

  defp valid_record?(
         %{
           id: id,
           tenant_key: :platform,
           generation: generation,
           status: "connected",
           catalog: catalog
         },
         _tenant
       )
       when is_binary(id) and byte_size(id) in 1..128 and is_integer(generation) and
              generation > 0 and is_list(catalog) do
    Enum.all?(catalog, &valid_tool?/1) and
      length(Enum.uniq_by(catalog, & &1["name"])) == length(catalog)
  end

  defp valid_record?(
         %{
           id: id,
           tenant_key: tenant,
           generation: generation,
           status: "connected",
           catalog: catalog
         },
         tenant
       )
       when is_binary(id) and is_binary(tenant) and byte_size(id) in 1..128 and
              is_integer(generation) and generation > 0 and is_list(catalog) do
    Enum.all?(catalog, &valid_tool?/1) and
      length(Enum.uniq_by(catalog, & &1["name"])) == length(catalog)
  end

  defp valid_record?(_, _), do: false

  defp valid_tool?(%{"name" => name, "inputSchema" => schema} = tool)
       when is_binary(name) and byte_size(name) in 1..128 and is_map(schema),
       do: is_binary(Map.get(tool, "description", ""))

  defp valid_tool?(_), do: false

  defp record_tools(record, names),
    do:
      record.catalog
      |> Enum.filter(&(Vxpipe.MCP.ArgumentValidator.validate_schema(&1["inputSchema"]) == :ok))
      |> Enum.map(fn tool ->
        entry = %{
          type: "mcp",
          integration: record.id,
          tool: tool["name"],
          description: Map.get(tool, "description", "")
        }

        case Map.fetch(names, {record.id, tool["name"]}) do
          {:ok, name} -> Map.put(entry, :registered_name, name)
          :error -> entry
        end
      end)
end
