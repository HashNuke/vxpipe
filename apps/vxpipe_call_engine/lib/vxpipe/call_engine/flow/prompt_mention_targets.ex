defmodule Vxpipe.CallEngine.Flow.PromptMentionTargets do
  @moduledoc false

  alias Vxpipe.CallEngine.Flow.{Participant, PromptVariable}
  alias Vxpipe.CallEngine.FlowValidation

  @spec validate([map()], map(), map(), map(), [String.t()]) ::
          :ok | {:error, {[String.t()], String.t()}}
  def validate(mentions, participant, participants, call_variables, base_path)
      when is_list(mentions) do
    mentions
    |> Enum.with_index()
    |> Enum.reduce_while(:ok, fn {mention, index}, :ok ->
      path = base_path ++ [Integer.to_string(index)]

      case validate_one(mention, participant, participants, call_variables, path) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp validate_one(mention, participant, participants, call_variables, path)
       when is_map(mention) do
    case Map.get(mention, :kind) do
      :participant ->
        with :ok <- reject_extra_keys(mention, [:section, :field, :tool_ref, :target], path) do
          validate_participant(mention, participant, participants, path)
        end

      :variable ->
        with :ok <-
               reject_extra_keys(
                 mention,
                 [:participant_ref, :syntax, :tool_ref, :target],
                 path
               ) do
          validate_variable(mention, participant, call_variables, path)
        end

      :tool ->
        with :ok <-
               reject_extra_keys(
                 mention,
                 [:participant_ref, :section, :field, :syntax],
                 path
               ) do
          validate_tool(mention, participant, path)
        end

      _ ->
        invalid(path ++ ["kind"], "must be a supported value")
    end
  end

  defp validate_one(_mention, _participant, _participants, _call_variables, path) do
    invalid(path, "must be an object")
  end

  defp validate_participant(mention, participant, participants, path) do
    with :ok <- check_participant_text(mention, path),
         :ok <-
           check_transfer(Map.get(mention, :participant_ref), participant, participants, path) do
      :ok
    end
  end

  defp check_participant_text(%{text: text, participant_ref: ref} = mention, path)
       when is_binary(text) and is_binary(ref) do
    case Map.get(mention, :syntax) do
      nil ->
        check_text(text, path)

      "qualified" ->
        if text == "@participant:" <> ref do
          :ok
        else
          invalid(path ++ ["text"], "must match its participant reference")
        end

      :qualified ->
        if text == "@participant:" <> ref do
          :ok
        else
          invalid(path ++ ["text"], "must match its participant reference")
        end

      _other ->
        invalid(path ++ ["syntax"], "must be a supported value")
    end
  end

  defp check_participant_text(_mention, path) do
    invalid(path ++ ["text"], "must contain valid label text")
  end

  defp check_text("@" <> label, path) do
    if FlowValidation.valid_participant_name?(label) do
      :ok
    else
      invalid(path ++ ["text"], "must contain valid label text")
    end
  end

  defp check_text(_text, path) do
    invalid(path ++ ["text"], "must start with @")
  end

  defp check_transfer(
         ref,
         %{transfers: transfers, flow_key: owner},
         participants,
         path
       )
       when is_binary(ref) and is_list(transfers) and is_map(participants) do
    with {:ok, destination} <- fetch_destination(ref, participants, path) do
      cond do
        ref not in transfers ->
          invalid(path, "must reference an allowed transfer destination")

        ref == owner ->
          invalid(path, "must reference another participant")

        not Participant.transfer_destination?(destination) ->
          invalid(path, "must reference an allowed transfer destination")

        true ->
          :ok
      end
    end
  end

  defp check_transfer(_ref, _participant, _participants, path) do
    invalid(path, "must reference an allowed transfer destination")
  end

  defp fetch_destination(ref, participants, path) do
    case Map.fetch(participants, ref) do
      {:ok, destination} -> {:ok, destination}
      :error -> invalid(path, "must reference a participant")
    end
  end

  defp reject_extra_keys(mention, forbidden, path) do
    case Enum.find(forbidden, &Map.has_key?(mention, &1)) do
      nil -> :ok
      field -> invalid(path ++ [Atom.to_string(field)], "is not supported for this mention kind")
    end
  end

  defp validate_variable(mention, participant, call_variables, path) do
    with :ok <-
           check_canonical(
             Map.get(mention, :text),
             Map.get(mention, :section),
             Map.get(mention, :field),
             path
           ),
         :ok <-
           check_schema(
             Map.get(mention, :section),
             Map.get(mention, :field),
             call_variables,
             path
           ),
         :ok <- check_grant(Map.get(mention, :section), participant, path) do
      :ok
    end
  end

  defp check_canonical(text, section, field, path)
       when is_binary(text) and is_binary(section) and is_binary(field) do
    if String.valid?(section) and String.valid?(field) and
         text == PromptVariable.canonical_text(section, field) do
      :ok
    else
      invalid(path ++ ["text"], "must match its section and field")
    end
  end

  defp check_canonical(_text, _section, _field, path) do
    invalid(path ++ ["text"], "must match its section and field")
  end

  defp check_schema(section, field, call_variables, path) do
    sections = if is_map(call_variables), do: Map.get(call_variables, :sections, %{}), else: %{}

    case Map.fetch(sections, section) do
      :error ->
        invalid(path ++ ["section"], "must reference a declared Call Variables section")

      {:ok, section_struct} ->
        properties = section_struct |> Map.get(:schema, %{}) |> Map.get("properties", %{})

        if is_map(properties) and Map.has_key?(properties, field) do
          :ok
        else
          invalid(path ++ ["field"], "must reference a declared Call Variable")
        end
    end
  end

  defp check_grant(section, %{variable_permissions: %{grants: grants}}, path)
       when is_map(grants) do
    case Map.get(grants, section) do
      :read -> :ok
      :read_write -> :ok
      _ -> invalid(path, "must have read access to its section")
    end
  end

  defp check_grant(_section, _participant, path) do
    invalid(path, "must have read access to its section")
  end

  @variable_tool_names ["read_variables", "update_variables", "update_variable"]

  defp validate_tool(mention, participant, path) do
    with :ok <- check_tool_text(mention, path),
         :ok <- check_tool_target(mention, participant, path) do
      :ok
    end
  end

  defp check_tool_text(%{text: text, tool_ref: ref}, path)
       when is_binary(text) and is_binary(ref) do
    if text == "@tool:" <> ref do
      :ok
    else
      invalid(path ++ ["text"], "must match its tool reference")
    end
  end

  defp check_tool_text(_mention, path) do
    invalid(path ++ ["text"], "must match its tool reference")
  end

  defp check_tool_target(%{tool_ref: ref, target: target}, participant, path)
       when is_binary(ref) and is_map(target) do
    case Map.get(target, :type) || Map.get(target, "type") do
      :participant_transfer ->
        check_transfer_tool(ref, target, participant, path)

      "participant_transfer" ->
        check_transfer_tool(ref, target, participant, path)

      :call_variable ->
        check_variable_tool(ref, target, participant, path)

      "call_variable" ->
        check_variable_tool(ref, target, participant, path)

      type when type in [:host, :platform, :mcp, "host", "platform", "mcp"] ->
        check_configured_tool(ref, target, participant, path)

      _other ->
        invalid(path ++ ["target", "type"], "must be a supported value")
    end
  end

  defp check_tool_target(_mention, _participant, path) do
    invalid(path, "must reference an enabled tool")
  end

  defp check_transfer_tool(ref, target, participant, path) do
    transfers = Map.get(participant, :transfers, [])

    cond do
      ref != "transfer" ->
        invalid(path, "must reference an enabled tool")

      map_size(normalize_target(target)) != 1 ->
        invalid(path, "must reference an enabled tool")

      not is_list(transfers) or transfers == [] ->
        invalid(path, "must reference an enabled tool")

      true ->
        :ok
    end
  end

  defp check_variable_tool(ref, target, participant, path) do
    tool = Map.get(target, :tool) || Map.get(target, "tool")
    grants = get_grants(participant)

    cond do
      ref != tool ->
        invalid(path, "must reference an enabled tool")

      tool not in @variable_tool_names ->
        invalid(path ++ ["target", "tool"], "must be a supported value")

      not is_map(grants) ->
        invalid(path, "must reference an enabled tool")

      tool == "read_variables" and map_size(grants) == 0 ->
        invalid(path, "must reference an enabled tool")

      tool in ["update_variables", "update_variable"] and
          not Enum.any?(grants, fn {_s, g} -> g == :read_write end) ->
        invalid(path, "must reference an enabled tool")

      true ->
        :ok
    end
  end

  defp check_configured_tool(ref, target, participant, path) do
    tools = Map.get(participant, :tools, %{})
    type = normalize_type(Map.get(target, :type) || Map.get(target, "type"))
    tool = Map.get(target, :tool) || Map.get(target, "tool")
    integration = Map.get(target, :integration) || Map.get(target, "integration")

    case fetch_selection(tools, ref) do
      :error ->
        invalid(path, "must reference an enabled tool")

      {:ok, selection} ->
        selection_type = Map.get(selection, :type)
        selection_tool = Map.get(selection, :tool)
        selection_integration = Map.get(selection, :integration)

        cond do
          selection_type != type ->
            invalid(path, "must reference an enabled tool")

          selection_tool != tool ->
            invalid(path, "must reference an enabled tool")

          type == :mcp and selection_integration != integration ->
            invalid(path, "must reference an enabled tool")

          type in [:host, :platform] and not is_nil(integration) ->
            invalid(path, "must reference an enabled tool")

          true ->
            :ok
        end
    end
  end

  defp fetch_selection(tools, ref) when is_map(tools) and is_binary(ref) do
    case Map.fetch(tools, ref) do
      {:ok, selection} when is_map(selection) -> {:ok, selection}
      _ -> :error
    end
  end

  defp fetch_selection(_tools, _ref), do: :error

  defp get_grants(participant) when is_map(participant) do
    vp = Map.get(participant, :variable_permissions)

    cond do
      is_map(vp) and is_map(Map.get(vp, :grants)) -> Map.get(vp, :grants)
      is_map(vp) -> vp
      true -> nil
    end
  end

  defp get_grants(_participant), do: nil

  defp normalize_target(target) when is_map(target) do
    Map.new(target, fn
      {"type", v} -> {:type, v}
      {"tool", v} -> {:tool, v}
      {"integration", v} -> {:integration, v}
      {k, v} -> {k, v}
    end)
  end

  defp normalize_type("host"), do: :host
  defp normalize_type("platform"), do: :platform
  defp normalize_type("mcp"), do: :mcp
  defp normalize_type(type) when is_atom(type), do: type
  defp normalize_type(_), do: nil

  defp invalid(path, reason), do: {:error, {path, reason}}
end
