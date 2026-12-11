defmodule Vxpipe.CallEngine.Flow.BriefingTemplate do
  @moduledoc """
  Private briefings use Solid's standard Liquid tags and filters. Call-variable
  references must exist in the flow schema. Templates can bind their own names,
  but cannot render other templates. Unset variables render as empty text.

  The final output is limited to 4096 bytes. RoomAuthority will bound execution
  time and memory by rendering in a supervised task with a timeout and max_heap_size.
  """

  alias Solid.Tags
  alias Vxpipe.CallEngine.Flow.VariableSchema
  alias Vxpipe.CallEngine.FlowValidation

  @tags Map.delete(Solid.Tag.default_tags(), "render")
  @filters Solid.StandardFilter.__info__(:functions)
           |> Enum.map(&elem(&1, 0))
           |> Enum.reject(&(&1 == :apply))
           |> MapSet.new(&Atom.to_string/1)
  @max_bytes 4096

  def compile_participants(participants, sections) do
    Enum.reduce_while(participants, {:ok, participants}, fn
      {_key, %{transfer_notice: nil}}, acc ->
        {:cont, acc}

      {key, owner}, {:ok, acc} ->
        case compile(owner.transfer_notice, sections) do
          {:ok, template} ->
            {:cont, {:ok, Map.put(acc, key, %{owner | briefing_template: template})}}

          {:error, reason} ->
            {:halt,
             FlowValidation.invalid(
               :invalid_flow,
               "The flow is invalid.",
               ["participants", key, "transfer_notice"],
               reason
             )}
        end
    end)
  end

  defp compile(text, sections) do
    case Solid.parse(text, tags: @tags) do
      {:ok, template} ->
        case validate(template.parsed_template, sections, MapSet.new()) do
          {:ok, _bindings} -> {:ok, template}
          :error -> {:error, "must use declared variable paths and standard Liquid filters"}
        end

      {:error, %Solid.TemplateError{errors: errors}} ->
        if Enum.any?(errors, &(&1.reason == "Unexpected tag 'render'")),
          do: {:error, "must not render other templates"},
          else: {:error, "must be a valid Liquid briefing template"}
    end
  end

  # The scope contains declared sections and the active iteration variables.
  # Assignments, captures and counters persist beyond the block that bound them.
  defp validate(%Tags.AssignTag{argument: target, object: rhs}, scope, bindings),
    do: bind_after(rhs, target, scope, bindings)

  defp validate(%Tags.CaptureTag{argument: target, body: body}, scope, bindings),
    do: bind_after(body, target, scope, bindings)

  defp validate(%Tags.CounterTag{argument: target}, _scope, bindings),
    do: {:ok, MapSet.put(bindings, to_string(target))}

  defp validate(%module{} = loop, scope, bindings)
       when module in [Tags.ForTag, Tags.TablerowTag] do
    loop_name = if module == Tags.ForTag, do: "forloop", else: "tablerowloop"
    inner = Map.merge(scope, %{loop_name => :iteration, loop.variable.identifier => :iteration})

    with {:ok, _} <- validate([loop.enumerable, loop_parameters(loop)], scope, bindings),
         {:ok, body} <- validate(loop.body, inner, bindings),
         {:ok, fallback} <- validate(Map.get(loop, :else_body, []), scope, bindings) do
      {:ok, MapSet.union(body, fallback)}
    end
  end

  defp validate(%Tags.IfTag{} = tag, scope, bindings) do
    branches = [{tag.condition, tag.body} | tag.elsifs] ++ [{nil, tag.else_body}]
    validate_branches(branches, scope, bindings)
  end

  defp validate(%Tags.CaseTag{} = tag, scope, bindings) do
    with {:ok, _} <- validate(tag.argument, scope, bindings),
         do: validate_branches(tag.cases, scope, bindings)
  end

  defp validate(%Solid.Variable{identifier: name, accesses: accesses}, scope, bindings) do
    cond do
      MapSet.member?(bindings, name) or Map.get(scope, name) == :iteration ->
        validate(accesses, scope, bindings)

      declared?(Map.get(scope, name), accesses) ->
        validate(accesses, scope, bindings)

      true ->
        :error
    end
  end

  defp validate(%Solid.Filter{} = filter, scope, bindings) do
    if MapSet.member?(@filters, filter.function),
      do: validate([filter.positional_arguments, filter.named_arguments], scope, bindings),
      else: :error
  end

  defp validate(nodes, scope, bindings) when is_list(nodes) do
    Enum.reduce_while(nodes, {:ok, bindings}, fn node, {:ok, current} ->
      case validate(node, scope, current) do
        {:ok, _} = ok -> {:cont, ok}
        :error -> {:halt, :error}
      end
    end)
  end

  defp validate(node, scope, bindings) when is_struct(node),
    do: validate(Map.from_struct(node), scope, bindings)

  defp validate(node, scope, bindings) when is_map(node),
    do: validate(Map.values(node), scope, bindings)

  defp validate(node, scope, bindings) when is_tuple(node),
    do: validate(Tuple.to_list(node), scope, bindings)

  defp validate(_, _, bindings), do: {:ok, bindings}

  defp bind_after(expression, target, scope, bindings) do
    with {:ok, current} <- validate(expression, scope, bindings),
         do: {:ok, MapSet.put(current, to_string(target))}
  end

  # Each alternative starts with the same bindings. Names introduced by any
  # possible branch may be read afterwards (and are empty if never assigned).
  defp validate_branches(branches, scope, bindings) do
    Enum.reduce_while(branches, {:ok, bindings}, fn branch, {:ok, acc} ->
      case validate(branch, scope, bindings) do
        {:ok, bound} -> {:cont, {:ok, MapSet.union(acc, bound)}}
        :error -> {:halt, :error}
      end
    end)
  end

  defp loop_parameters(%Tags.ForTag{
         parameters: %{offset: %Solid.Variable{identifier: "continue", accesses: []}} = parameters
       }),
       do: Map.delete(parameters, :offset)

  defp loop_parameters(loop), do: loop.parameters

  # First resolve the authored section property. Subsequent selectors follow the
  # declared schema, including Liquid's array indexes and collection accessors.
  defp declared?(%{schema: schema}, [%Solid.AccessLiteral{value: field} | rest]) do
    schema
    |> VariableSchema.property([field])
    |> declared_access?(rest)
  end

  defp declared?(_, _), do: false

  defp declared_access?(nil, _), do: false
  defp declared_access?(_schema, []), do: true

  defp declared_access?(schema, [access | rest]) do
    key =
      case access do
        %Solid.AccessLiteral{value: value} -> value
        %Solid.AccessVariable{} -> :index
      end

    child = VariableSchema.property(schema, [key]) || liquid_property(schema, key)
    declared_access?(child, rest)
  end

  defp liquid_property(%{"type" => type} = schema, key) do
    case {List.wrap(type) -- ["null"], key} do
      {[collection], "size"} when collection in ["array", "string", "object"] ->
        %{"type" => "integer"}

      {["array"], index} when is_integer(index) or index in [:index, "first", "last"] ->
        Map.get(schema, "items", %{})

      {["string"], end_key} when end_key in ["first", "last"] ->
        %{"type" => "string"}

      _ ->
        nil
    end
  end

  defp liquid_property(_, _), do: nil

  @spec render(Solid.Template.t(), map()) ::
          {:ok, binary()} | {:error, :output_too_large | :render_failed}
  def render(%Solid.Template{} = template, variables) when is_map(variables) do
    case Solid.render(template, variables, strict_filters: true) do
      {:ok, result, []} ->
        if IO.iodata_length(result) <= @max_bytes,
          do: {:ok, IO.iodata_to_binary(result)},
          else: {:error, :output_too_large}

      _ ->
        {:error, :render_failed}
    end
  rescue
    _ -> {:error, :render_failed}
  end
end
