defmodule Vxpipe.CallEngine.Flow.PromptMentionTargets do
  @moduledoc false

  alias Vxpipe.CallEngine.CallVariables.Binding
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

  defp validate_tool(%{text: text, tool_ref: ref, target: target}, participant, path) do
    cond do
      text != "@tool:" <> ref -> invalid(path ++ ["text"], "must match its tool reference")
      enabled_tool?(ref, target, participant) -> :ok
      true -> invalid(path, "must reference an enabled tool")
    end
  end

  defp enabled_tool?("transfer", %{type: :participant_transfer}, %{transfers: [_ | _]}), do: true

  defp enabled_tool?(ref, %{type: :call_variable, tool: ref}, %{
         variable_permissions: %{grants: grants}
       })
       when is_map(grants) do
    Enum.any?(Binding.actions(grants), fn action -> action.definition().name == ref end)
  end

  defp enabled_tool?(ref, %{type: type} = target, %{tools: tools})
       when type in [:host, :platform, :mcp] and is_map(tools) do
    case Map.fetch(tools, ref) do
      {:ok, selection} when is_map(selection) ->
        Map.take(selection, Map.keys(target)) == target

      _ ->
        false
    end
  end

  defp enabled_tool?(_ref, _target, _participant), do: false

  defp invalid(path, reason), do: {:error, {path, reason}}
end
