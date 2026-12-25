defmodule Vxpipe.CallEngine.FlowDefinitionCompiler.Prompts do
  @moduledoc false

  alias Vxpipe.CallEngine.{FlowDefinition, FlowValidation, ResolvedCallPlan}
  alias Vxpipe.CallEngine.CallVariables.Binding, as: VariablesBinding
  alias Vxpipe.CallEngine.Flow.PromptMentions
  alias Vxpipe.CallEngine.Tool.Idle

  def resolve(participants, %FlowDefinition{} = flow_definition, sources) do
    participants
    |> Enum.sort_by(fn {flow_key, _} -> flow_key end)
    |> Enum.reduce_while({:ok, participants}, fn {flow_key, resolved}, {:ok, acc} ->
      case resolve_prompt_after_tools(resolved, flow_definition, sources) do
        {:ok, prompt} ->
          {:cont, {:ok, Map.put(acc, flow_key, %{resolved | prompt: prompt})}}

        {:error, _} = error ->
          {:halt, error}
      end
    end)
  end

  defp resolve_prompt_after_tools(%ResolvedCallPlan.Participant{kind: :entry}, _flow, _sources),
    do: {:ok, nil}

  defp resolve_prompt_after_tools(
         %ResolvedCallPlan.Participant{kind: :human} = resolved,
         %FlowDefinition{} = flow_definition,
         _sources
       ) do
    source = Map.fetch!(flow_definition.participants, resolved.flow_key)
    mentions = Map.get(source, :prompt_mentions, [])

    if mentions == [] do
      {:ok, nil}
    else
      invalid(
        ["participants", resolved.flow_key, "prompt_mentions"],
        "is not supported for this participant type"
      )
    end
  end

  defp resolve_prompt_after_tools(
         %ResolvedCallPlan.Participant{} = resolved,
         %FlowDefinition{} = flow_definition,
         sources
       ) do
    {source, aliases} =
      Map.get_lazy(sources, resolved.flow_key, fn ->
        {Map.fetch!(flow_definition.participants, resolved.flow_key), %{}}
      end)

    effective =
      if is_list(source.prompt_mentions) and
           Enum.any?(source.prompt_mentions, &match?(%{kind: :tool}, &1)) do
        registered = effective_tools(resolved)

        Enum.reduce(aliases, registered, fn {authored, name}, lookup ->
          case Map.fetch(registered, name) do
            {:ok, binding} -> Map.put(lookup, authored, binding)
            :error -> lookup
          end
        end)
      else
        %{}
      end

    PromptMentions.compile_resolved(
      source.prompt,
      Map.get(source, :prompt_mentions, []),
      source,
      flow_definition.participants,
      flow_definition.call_variables,
      schema_version: flow_definition.schema_version,
      effective_tools: effective
    )
  end

  defp effective_tools(%ResolvedCallPlan.Participant{} = resolved) do
    speech? = speech_activation?(resolved)

    from_bindings =
      resolved.tools
      |> Enum.reject(fn {_alias_name, binding} -> speech? and idle_binding?(binding) end)
      |> Map.new(fn {alias_name, binding} ->
        {alias_name, effective_identity(binding)}
      end)

    from_variables =
      resolved
      |> variable_tool_names()
      |> Map.new(fn name -> {name, %{type: :call_variable, tool: name, name: name}} end)

    Map.merge(from_bindings, from_variables)
  end

  defp speech_activation?(%ResolvedCallPlan.Participant{
         capabilities: %{speech_to_speech: selection}
       })
       when not is_nil(selection),
       do: true

  defp speech_activation?(_resolved), do: false

  defp idle_binding?(%{type: :platform, action: action}) when is_atom(action),
    do: action == Idle

  defp idle_binding?(_binding), do: false

  defp effective_identity(%{type: :participant_transfer} = binding) do
    %{type: :participant_transfer, name: Map.get(binding, :name, "transfer")}
  end

  defp effective_identity(%{type: :mcp, remote: remote} = binding) when is_map(remote) do
    %{
      type: :mcp,
      integration: Map.get(remote, :integration_id),
      tool: Map.get(remote, :remote_name),
      name: Map.get(binding, :name)
    }
  end

  defp effective_identity(%{type: type, action: action} = binding)
       when type in [:host, :platform] and is_atom(action) do
    if Code.ensure_loaded?(action) and function_exported?(action, :definition, 0) do
      %{type: type, tool: action.definition().name, name: Map.get(binding, :name)}
    else
      %{type: type, tool: Map.get(binding, :name), name: Map.get(binding, :name)}
    end
  end

  defp effective_identity(%{type: type} = binding) when type in [:host, :platform] do
    %{type: type, tool: Map.get(binding, :name), name: Map.get(binding, :name)}
  end

  defp effective_identity(%{type: type} = binding) do
    %{type: type, name: Map.get(binding, :name)}
  end

  defp variable_tool_names(%ResolvedCallPlan.Participant{
         variable_permissions: %{grants: grants}
       })
       when is_map(grants) do
    grants
    |> VariablesBinding.actions()
    |> Enum.map(& &1.definition().name)
  end

  defp variable_tool_names(_resolved), do: []

  defp invalid(path, reason),
    do:
      FlowValidation.invalid(
        :flow_resolution_failed,
        "The flow could not be resolved.",
        path,
        reason
      )
end
