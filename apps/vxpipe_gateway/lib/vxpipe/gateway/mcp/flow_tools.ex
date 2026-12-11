defmodule Vxpipe.Gateway.MCP.FlowTools do
  @moduledoc "MCP schemas and projections over the shared flow operations."

  alias Vxpipe.Calls
  alias Vxpipe.Calls.{FlowErrors, ProviderCatalogErrors}
  alias Vxpipe.Gateway.{FlowJSON, CatalogPage}

  @tenant %{tenant_key: %{type: "string", pattern: "^[A-Za-z0-9_-]{16}$"}}
  @identity Map.put(@tenant, :flow_id, %{
              type: "string",
              minLength: 1,
              maxLength: 128,
              pattern: "^[^\\x00\\r\\n]+$"
            })
  @revision %{type: "integer", minimum: 1, maximum: 2_147_483_647}
  @paging %{
    page: %{type: "integer", minimum: 1, maximum: 2_147_483_647, default: 1},
    page_size: %{type: "integer", minimum: 1, maximum: 50, default: 25}
  }
  @catalog Map.merge(@tenant, @paging)
           |> Map.put(:capability, %{
             type: "string",
             enum:
               ~w(speech_to_text output_speech_to_text text_to_speech speech_to_speech model_inference)
           })
  @write_names ~w(create_flow update_flow publish_flow_revision)
  @services put_in(
              @catalog,
              [:capability, :enum],
              @catalog.capability.enum ++ ~w(telephony tools)
            )
  @definitions [
    {"list_flows", "List a tenant's flows with bounded pagination.", Map.merge(@tenant, @paging),
     ["tenant_key"]},
    {"get_flow",
     "Read portable source and revision metadata; defaults to the latest saved revision.",
     Map.put(@identity, :revision, @revision), ["tenant_key", "flow_id"]},
    {"create_flow",
     "Save a new draft with a server-generated ID. Does not publish or start a call.",
     Map.put(@tenant, :flow_definition, %{type: "object"}), ["tenant_key", "flow_definition"]},
    {"update_flow",
     "Append a complete source replacement as a draft revision of an existing flow. Does not publish.",
     Map.merge(@identity, %{
       flow_definition: %{type: "object"},
       base_revision: %{type: "integer", minimum: 1, maximum: 2_147_483_647}
     }), ["tenant_key", "flow_id", "flow_definition"]},
    {"publish_flow_revision",
     "Explicitly publish a saved, valid revision. Does not start a call.",
     Map.put(@identity, :revision, @revision), ["tenant_key", "flow_id", "revision"]},
    {"list_services",
     "List configured services visible in this tenant. Includes permitted platform connections and saved tenant MCPs. Optionally filter by capability. Native service values are provider IDs (for example telnyx); MCP service values identify tool integrations.",
     @services, ["tenant_key"]},
    {"list_provider_models", "List public models and their supported voice and language options.",
     Map.put(@catalog, :provider, %{type: "string", minLength: 1, maxLength: 128}),
     ["tenant_key", "provider", "capability"]}
  ]
  @tools Enum.map(@definitions, fn {name, description, properties, required} ->
           read? = name not in @write_names

           %{
             name: name,
             description: description,
             inputSchema: %{
               type: "object",
               additionalProperties: false,
               properties: properties,
               required: required
             },
             annotations: %{
               readOnlyHint: read?,
               destructiveHint: not read?,
               idempotentHint: read?,
               openWorldHint: false
             }
           }
         end)

  def definitions, do: @tools

  def names, do: Enum.map(@tools, & &1.name)

  def list(actor),
    do: Enum.filter(@tools, &(Calls.authorize_flows(actor, action(&1.name)) == :ok))

  def authorize(actor, name, arguments) do
    with {:ok, arguments} <- validate(name, arguments) do
      case Calls.authorize_flows(actor, action(name)) do
        :ok -> {:ok, arguments}
        {:error, _reason} -> {:error, :forbidden}
      end
    end
  end

  def call(actor, "list_flows", args, options) do
    paging = [page: args["page"], limit: args["page_size"]]

    with {:ok, page} <-
           Calls.list_operator_flows(actor, args["tenant_key"], paging ++ options) do
      projected = FlowJSON.page(page)

      items =
        Enum.map(
          projected.flows,
          &(Map.take(&1, [
              :latest_revision,
              :published_revision,
              :published_version,
              :unpublished_changes
            ])
            |> Map.put(:flow_id, &1.id))
        )

      {:ok, %{items: items, pagination: projected.pagination}}
    end
  end

  def call(actor, "get_flow", args, options) do
    with {:ok, fetched} <-
           Calls.fetch_operator_flow(
             actor,
             args["tenant_key"],
             args["flow_id"],
             Keyword.put(options, :revision, args["revision"])
           ) do
      %{flow: flow} = FlowJSON.read(fetched)

      result =
        Map.take(flow, [
          :flow_id,
          :revision,
          :latest_revision,
          :published_revision,
          :participant_key_floor,
          :publication,
          :validation_errors
        ])

      {:ok, Map.put(result, :flow_definition, flow.source)}
    end
  end

  def call(actor, name, args, options) when name in ["create_flow", "update_flow"] do
    options =
      if name == "update_flow",
        do: Keyword.put(options, :flow_id, args["flow_id"]),
        else: Keyword.delete(options, :flow_id)

    options =
      if name == "update_flow" do
        case args["base_revision"] do
          revision when is_integer(revision) and revision > 0 ->
            Keyword.put(options, :base_revision, revision)

          _ ->
            options
        end
      else
        Keyword.delete(options, :base_revision)
      end

    with {:ok, revision} <-
           Calls.save_authorized_flow(
             actor,
             args["tenant_key"],
             args["flow_definition"],
             options
           ) do
      {:ok,
       revision
       |> FlowJSON.write_revision()
       |> Map.take([
         :flow_id,
         :revision,
         :validation_errors,
         :validation_warnings,
         :publication
       ])}
    end
  end

  def call(actor, "publish_flow_revision", args, options) do
    with {:ok, revision} <-
           Calls.publish_authorized_flow(
             actor,
             args["tenant_key"],
             args["flow_id"],
             args["revision"],
             options
           ) do
      projection = FlowJSON.write_revision(revision)

      published_revision =
        if revision.publication, do: revision.publication.revision, else: revision.revision

      {:ok,
       projection
       |> Map.take([:flow_id, :publication, :validation_warnings])
       |> Map.put(:published_revision, published_revision)}
    end
  end

  def call(actor, "list_services", args, options) do
    with {:ok, %{services: services}} <-
           Calls.list_services(actor, args["tenant_key"], args["capability"], options),
         do: CatalogPage.paginate(services, args["page"], args["page_size"])
  end

  def call(actor, "list_provider_models", args, options) do
    with {:ok, %{models: models}} <-
           Calls.list_provider_models(
             actor,
             args["tenant_key"],
             args["provider"],
             args["capability"],
             options
           ),
         do: CatalogPage.paginate(models, args["page"], args["page_size"])
  end

  def error(name, reason) when name in ["list_flows", "get_flow"] do
    {_status, projected} = FlowErrors.read_response(reason)
    projected
  end

  def error(_name, reason) when reason in [:flow_page_out_of_range, :page_out_of_range],
    do: %{code: "page_out_of_range"}

  def error(name, reason) when name in ["list_services", "list_provider_models"] do
    {_status, projected} = ProviderCatalogErrors.response(reason)
    projected
  end

  def error(_name, reason) do
    {_status, projected} = FlowErrors.response(reason)
    projected
  end

  defp action(name), do: if(name in @write_names, do: :write, else: :read)

  defp validate(name, arguments) when is_map(arguments) do
    with %{inputSchema: schema} <- Enum.find(@tools, &(&1.name == name)),
         {:ok, validated} <- Vxpipe.Gateway.MCP.ToolArguments.validate(arguments, schema) do
      {:ok, validated}
    else
      _invalid -> {:error, :invalid_tool_arguments}
    end
  end

  defp validate(_name, _arguments), do: {:error, :invalid_tool_arguments}
end
