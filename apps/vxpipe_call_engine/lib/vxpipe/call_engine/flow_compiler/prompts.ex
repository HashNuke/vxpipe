defmodule Vxpipe.CallEngine.FlowCompiler.Prompts do
  @moduledoc false

  alias Vxpipe.CallEngine.{Flow, FlowValidation, ResolvedCallPlan}
  alias Vxpipe.CallEngine.Flow.PromptMentions

  def resolve(participants, %Flow{} = flow, sources) do
    participants
    |> Enum.sort_by(fn {flow_key, _} -> flow_key end)
    |> Enum.reduce_while({:ok, participants}, fn {flow_key, resolved}, {:ok, acc} ->
      case resolve_prompt_after_tools(resolved, flow, sources) do
        {:ok, prompt} ->
          {:cont, {:ok, Map.put(acc, flow_key, %{resolved | prompt: prompt})}}

        {:error, _} = error ->
          {:halt, error}
      end
    end)
  end

  defp resolve_prompt_after_tools(
         %ResolvedCallPlan.Participant{kind: :human} = resolved,
         %Flow{} = flow,
         _sources
       ) do
    source = Map.fetch!(flow.participants, resolved.flow_key)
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
         %Flow{} = flow,
         sources
       ) do
    {source, aliases} =
      Map.get_lazy(sources, resolved.flow_key, fn ->
        {Map.fetch!(flow.participants, resolved.flow_key), %{}}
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
      flow.participants,
      flow.call_variables,
      schema_version: flow.schema_version,
      effective_tools: effective
    )
  end

  defp effective_tools(%ResolvedCallPlan.Participant{} = resolved) do
    from_bindings =
      Map.new(resolved.tools, fn {alias_name, binding} ->
        {alias_name, effective_identity(binding)}
      end)

    from_variables =
      resolved
      |> variable_tool_names()
      |> Map.new(fn name -> {name, %{type: :call_variable, tool: name, name: name}} end)

    Map.merge(from_bindings, from_variables)
  end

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
       when type in [:host, :platform] do
    underlying =
      try do
        action.definition().name
      rescue
        _ -> Map.get(binding, :name)
      catch
        _, _ -> Map.get(binding, :name)
      end

    %{type: type, tool: underlying, name: Map.get(binding, :name)}
  end

  defp effective_identity(%{type: type} = binding) do
    %{type: type, name: Map.get(binding, :name)}
  end

  defp variable_tool_names(%ResolvedCallPlan.Participant{variable_permissions: %{grants: grants}})
       when is_map(grants) and map_size(grants) > 0 do
    base = ["read_variables"]

    if Enum.any?(grants, fn {_s, g} -> g == :read_write end) do
      base ++ ["update_variables", "update_variable"]
    else
      base
    end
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
