defmodule Vxpipe.Calls.CallPlanCompiler do
  @moduledoc false

  alias Vxpipe.CallEngine

  alias Vxpipe.Calls.{
    CallDurationSettings,
    SavedMCPCatalog,
    SavedMCPCompilationCatalog,
    SavedMCPToolNames,
    TelephonyPlanBindings
  }

  @spec compile(
          Vxpipe.CallEngine.FlowDefinition.t(),
          Vxpipe.CallEngine.CallInvocation.t(),
          keyword()
        ) ::
          {:ok, Vxpipe.CallEngine.ResolvedCallPlan.t()}
          | {:error,
             Vxpipe.CallEngine.Error.t()
             | :call_duration_settings_unavailable
             | :registries_unavailable
             | :mcp_catalog_unavailable}
  def compile(flow_definition, invocation, options) when is_list(options) do
    with {:ok, registries} <- registries(options),
         {:ok, duration_options} <-
           CallDurationSettings.compiler_options(invocation.tenant_id, options),
         {:ok, flow_definition, engine_options} <- engine_options(flow_definition, invocation.tenant_id, options),
         {:ok, plan} <-
           CallEngine.compile_flow(
             flow_definition,
             invocation,
             registries,
             engine_options ++ duration_options ++ Keyword.take(options, [:draft_validation])
           ) do
      with {:ok, plan} <-
             Vxpipe.CallEngine.AgentProtocol.pin(plan, Keyword.get(options, :agent_protocol)),
           do: TelephonyPlanBindings.pin(plan, options)
    end
  end

  defp registries(options) do
    configured = Application.get_env(:vxpipe_calls, Vxpipe.Calls, [])

    case Keyword.get(options, :registries, Keyword.get(configured, :registries)) do
      value when is_map(value) -> {:ok, value}
      _unavailable -> {:error, :registries_unavailable}
    end
  end

  defp engine_options(flow_definition, tenant, options) do
    case Keyword.fetch(options, :mcp_catalog_store) do
      {:ok, catalog_store} -> {:ok, flow_definition, [mcp_catalog_store: catalog_store]}
      :error -> saved_catalog_options(flow_definition, tenant, options)
    end
  end

  defp saved_catalog_options(flow_definition, tenant, options) do
    remote? =
      Enum.any?(flow_definition.participants, fn {_key, participant} ->
        Enum.any?(participant.tools, fn {_name, selection} -> selection.type == :mcp end)
      end)

    if remote? do
      with {:ok, records} <- SavedMCPCatalog.records(tenant, options),
           {:ok, catalog} <- SavedMCPCompilationCatalog.from_records(tenant, records) do
        {upgraded, sources} =
          SavedMCPToolNames.prepare_registration(flow_definition, SavedMCPToolNames.from_records(records))

        {:ok, upgraded, [mcp_catalog_store: catalog, prompt_sources: sources]}
      end
    else
      {:ok, flow_definition, []}
    end
  end
end
