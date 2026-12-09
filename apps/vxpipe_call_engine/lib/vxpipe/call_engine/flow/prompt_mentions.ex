defmodule Vxpipe.CallEngine.Flow.PromptMentions do
  @moduledoc false

  alias Vxpipe.CallEngine.Flow.CapabilityRequirements
  alias Vxpipe.CallEngine.Flow.PromptMarkdown
  alias Vxpipe.CallEngine.Flow.PromptMentionRanges
  alias Vxpipe.CallEngine.Flow.PromptMentionTargets
  alias Vxpipe.CallEngine.Flow.PromptVariable
  alias Vxpipe.CallEngine.FlowValidation

  @max_prompt_bytes 32_768
  @editable_versions ["20261125.01", "20261128.01"]

  @validate_code :invalid_flow
  @validate_message "The flow is invalid."
  @resolve_code :flow_resolution_failed
  @resolve_message "The flow could not be resolved."

  @type tool_target ::
          %{type: :participant_transfer}
          | %{type: :call_variable, tool: String.t()}
          | %{type: :host, tool: String.t()}
          | %{type: :platform, tool: String.t()}
          | %{type: :mcp, integration: String.t(), tool: String.t()}

  @type mention :: %{
          required(:start) => non_neg_integer(),
          required(:end) => pos_integer(),
          required(:text) => String.t(),
          required(:kind) => :participant | :variable | :tool,
          optional(:syntax) => String.t(),
          optional(:participant_ref) => String.t(),
          optional(:section) => String.t(),
          optional(:field) => String.t(),
          optional(:tool_ref) => String.t(),
          optional(:target) => tool_target()
        }

  @spec parse(term(), [String.t()]) :: {:ok, [mention()]} | {:error, term()}
  def parse(value, path) when is_list(value) do
    value
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {entry, index}, {:ok, acc} ->
      case parse_entry(entry, path ++ [Integer.to_string(index)]) do
        {:ok, mention} -> {:cont, {:ok, [mention | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, reversed} -> {:ok, Enum.reverse(reversed)}
      {:error, _} = error -> error
    end
  end

  def parse(_value, path) do
    invalid(path, "must be an array")
  end

  defp parse_entry(entry, path) when is_map(entry) do
    with {:ok, input} <-
           FlowValidation.normalize_map(
             entry,
             [
               :start,
               :end,
               :text,
               :kind,
               :syntax,
               :participant_ref,
               :section,
               :field,
               :tool_ref,
               :target
             ],
             @validate_code,
             @validate_message,
             path
           ),
         {:ok, start} <- parse_offset(Map.get(input, :start), path ++ ["start"]),
         {:ok, finish} <- parse_offset(Map.get(input, :end), path ++ ["end"]),
         {:ok, text} <- parse_text(Map.get(input, :text), path ++ ["text"]),
         {:ok, kind} <- parse_kind(Map.get(input, :kind), path ++ ["kind"]) do
      case kind do
        :participant ->
          with {:ok, ref} <-
                 parse_ref(Map.get(input, :participant_ref), path ++ ["participant_ref"]),
               {:ok, syntax} <- parse_syntax(Map.fetch(input, :syntax), path ++ ["syntax"]),
               :ok <- reject_extra(input, [:section, :field, :tool_ref, :target], path) do
            base = %{
              start: start,
              end: finish,
              text: text,
              kind: :participant,
              participant_ref: ref
            }

            mention =
              if is_nil(syntax), do: base, else: Map.put(base, :syntax, syntax)

            {:ok, mention}
          end

        :variable ->
          with {:ok, section} <- parse_ref(Map.get(input, :section), path ++ ["section"]),
               {:ok, field} <- parse_field(Map.get(input, :field), path ++ ["field"]),
               :ok <- reject_extra(input, [:participant_ref, :syntax, :tool_ref, :target], path) do
            {:ok,
             %{
               start: start,
               end: finish,
               text: text,
               kind: :variable,
               section: section,
               field: field
             }}
          end

        :tool ->
          with {:ok, ref} <- parse_ref(Map.get(input, :tool_ref), path ++ ["tool_ref"]),
               {:ok, target} <- parse_target(Map.get(input, :target), path ++ ["target"]),
               :ok <-
                 reject_extra(
                   input,
                   [:participant_ref, :section, :field, :syntax],
                   path
                 ) do
            {:ok,
             %{
               start: start,
               end: finish,
               text: text,
               kind: :tool,
               tool_ref: ref,
               target: target
             }}
          end
      end
    end
  end

  defp parse_entry(_entry, path) do
    invalid(path, "must be an object")
  end

  defp parse_offset(value, _path) when is_integer(value) and value >= 0, do: {:ok, value}

  defp parse_offset(_value, path) do
    invalid(path, "must be a non-negative integer")
  end

  defp parse_text(value, path) when is_binary(value) and value != "" do
    if String.valid?(value) do
      {:ok, value}
    else
      invalid(path, "must be valid UTF-8 text")
    end
  end

  defp parse_text(_value, path) do
    invalid(path, "must be a non-empty string")
  end

  defp parse_kind("participant", _path), do: {:ok, :participant}
  defp parse_kind("variable", _path), do: {:ok, :variable}
  defp parse_kind("tool", _path), do: {:ok, :tool}
  defp parse_kind(:participant, _path), do: {:ok, :participant}
  defp parse_kind(:variable, _path), do: {:ok, :variable}
  defp parse_kind(:tool, _path), do: {:ok, :tool}

  defp parse_kind(_value, path) do
    invalid(path, "must be a supported value")
  end

  defp parse_syntax(:error, _path), do: {:ok, nil}

  defp parse_syntax({:ok, syntax}, _path) when syntax in ["qualified", :qualified],
    do: {:ok, "qualified"}

  defp parse_syntax(_value, path) do
    invalid(path, "must be a supported value")
  end

  defp parse_target(value, path) when is_map(value) do
    with {:ok, input} <-
           FlowValidation.normalize_map(
             value,
             [:type, :tool, :integration],
             @validate_code,
             @validate_message,
             path
           ),
         {:ok, type} <- parse_target_type(Map.get(input, :type), path ++ ["type"]) do
      case type do
        :participant_transfer ->
          with :ok <- reject_extra(input, [:tool, :integration], path) do
            {:ok, %{type: :participant_transfer}}
          end

        :call_variable ->
          with {:ok, tool} <- parse_target_tool(Map.get(input, :tool), path ++ ["tool"]),
               :ok <- reject_extra(input, [:integration], path) do
            if Vxpipe.CallEngine.CallVariables.Binding.variable_tool?(tool) do
              {:ok, %{type: :call_variable, tool: tool}}
            else
              invalid(path ++ ["tool"], "must be a supported value")
            end
          end

        :host ->
          with {:ok, tool} <- parse_target_tool(Map.get(input, :tool), path ++ ["tool"]),
               :ok <- reject_extra(input, [:integration], path) do
            {:ok, %{type: :host, tool: tool}}
          end

        :platform ->
          with {:ok, tool} <- parse_target_tool(Map.get(input, :tool), path ++ ["tool"]),
               :ok <- reject_extra(input, [:integration], path) do
            {:ok, %{type: :platform, tool: tool}}
          end

        :mcp ->
          with {:ok, integration} <-
                 parse_ref(Map.get(input, :integration), path ++ ["integration"]),
               {:ok, tool} <- parse_target_tool(Map.get(input, :tool), path ++ ["tool"]) do
            {:ok, %{type: :mcp, integration: integration, tool: tool}}
          end
      end
    end
  end

  defp parse_target(_value, path) do
    invalid(path, "must be an object")
  end

  defp parse_target_type("participant_transfer", _path), do: {:ok, :participant_transfer}
  defp parse_target_type("call_variable", _path), do: {:ok, :call_variable}
  defp parse_target_type("host", _path), do: {:ok, :host}
  defp parse_target_type("platform", _path), do: {:ok, :platform}
  defp parse_target_type("mcp", _path), do: {:ok, :mcp}
  defp parse_target_type(:participant_transfer, _path), do: {:ok, :participant_transfer}
  defp parse_target_type(:call_variable, _path), do: {:ok, :call_variable}
  defp parse_target_type(:host, _path), do: {:ok, :host}
  defp parse_target_type(:platform, _path), do: {:ok, :platform}
  defp parse_target_type(:mcp, _path), do: {:ok, :mcp}

  defp parse_target_type(_value, path) do
    invalid(path, "must be a supported value")
  end

  defp parse_target_tool(value, path) when is_binary(value) do
    FlowValidation.identifier(value, @validate_code, @validate_message, path)
  end

  defp parse_target_tool(_value, path) do
    invalid(path, "must be a string")
  end

  defp parse_ref(value, path) when is_binary(value) do
    FlowValidation.identifier(value, @validate_code, @validate_message, path)
  end

  defp parse_ref(_value, path) do
    invalid(path, "must be a string")
  end

  defp parse_field(value, path) when is_binary(value) and value != "" do
    if String.valid?(value) and not String.contains?(value, ["\n", "\r", "\0"]) and
         not Regex.match?(~r/[\p{Cc}]/u, value) do
      {:ok, value}
    else
      invalid(path, "must be a non-empty string")
    end
  end

  defp parse_field(_value, path) do
    invalid(path, "must be a string")
  end

  defp reject_extra(input, forbidden, path) do
    case Enum.find(forbidden, &Map.has_key?(input, &1)) do
      nil -> :ok
      field -> invalid(path ++ [Atom.to_string(field)], "is not supported for this mention kind")
    end
  end

  @spec validate_flow(map(), map(), String.t(), struct()) :: :ok | {:error, term()}
  def validate_flow(participants, call_variables, schema_version, defaults) do
    participants
    |> Enum.sort_by(fn {flow_key, _} -> flow_key end)
    |> Enum.reduce_while(:ok, fn {flow_key, participant}, :ok ->
      mentions = Map.get(participant, :prompt_mentions, [])

      cond do
        mentions == [] ->
          {:cont, :ok}

        Map.get(participant, :kind) != :agent ->
          {:halt,
           invalid(
             ["participants", flow_key, "prompt_mentions"],
             "is not supported for this participant type"
           )}

        schema_version not in @editable_versions ->
          {:halt,
           invalid(
             ["participants", flow_key, "prompt_mentions"],
             "is not supported in this schema version"
           )}

        true ->
          case do_validate(
                 Map.get(participant, :prompt),
                 mentions,
                 mentionable_tools(participant, defaults),
                 participants,
                 call_variables
               ) do
            {:ok, _} -> {:cont, :ok}
            {:error, {path, reason}} -> {:halt, invalid(path, reason)}
          end
      end
    end)
  end

  # Speech activation omits the platform idle action, including local aliases.
  defp mentionable_tools(participant, defaults) do
    case CapabilityRequirements.effective_ref(participant, defaults, :speech_to_speech) do
      {nil, _path} ->
        participant

      {_selection, _path} ->
        tools =
          Map.reject(participant.tools, fn
            {_ref, %{type: :platform, tool: "idle"}} -> true
            _entry -> false
          end)

        %{participant | tools: tools}
    end
  end

  @spec compile_resolved(String.t(), [mention()], map(), map(), map(), keyword()) ::
          {:ok, String.t()} | {:error, term()}
  def compile_resolved(prompt, mentions, participant, participants, call_variables, opts \\ [])

  def compile_resolved(
        prompt,
        mentions,
        %{flow_key: _} = participant,
        participants,
        call_variables,
        opts
      )
      when is_binary(prompt) and is_map(participants) do
    schema_version = Keyword.get(opts, :schema_version, List.last(@editable_versions))
    flow_key = Map.get(participant, :flow_key, "<unknown>")
    base = ["participants", flow_key, "prompt_mentions"]

    cond do
      mentions != [] and Map.get(participant, :kind) != :agent ->
        resolve_invalid(
          ["participants", flow_key, "prompt_mentions"],
          "is not supported for this participant type"
        )

      mentions != [] and schema_version not in @editable_versions ->
        resolve_invalid(
          ["participants", flow_key, "prompt_mentions"],
          "is not supported in this schema version"
        )

      mentions == [] ->
        case do_validate(prompt, [], participant, participants, call_variables, opts) do
          {:ok, resolved} -> {:ok, resolved}
          {:error, {path, reason}} -> resolve_invalid(path, reason)
        end

      true ->
        case parse(mentions, base) do
          {:ok, parsed} ->
            case do_validate(prompt, parsed, participant, participants, call_variables, opts) do
              {:ok, resolved} -> {:ok, resolved}
              {:error, {path, reason}} -> resolve_invalid(path, reason)
            end

          {:error, %Vxpipe.CallEngine.Error{details: %{"path" => path, "reason" => reason}}} ->
            resolve_invalid(path, reason)
        end
    end
  end

  def compile_resolved(_prompt, _mentions, participant, _participants, _call_variables, _opts) do
    flow_key =
      if is_map(participant), do: Map.get(participant, :flow_key, "<unknown>"), else: "<unknown>"

    resolve_invalid(["participants", flow_key, "prompt"], "is not a validated prompt")
  end

  defp do_validate(prompt, mentions, participant, participants, call_variables, opts \\ [])

  defp do_validate(prompt, [], participant, _participants, _call_variables, _opts)
       when is_binary(prompt) do
    flow_key = Map.get(participant, :flow_key, "<unknown>")

    cond do
      byte_size(prompt) > @max_prompt_bytes ->
        {:error,
         {["participants", flow_key, "prompt"], "must be at most #{@max_prompt_bytes} bytes"}}

      not String.valid?(prompt) ->
        {:error, {["participants", flow_key, "prompt"], "must be valid UTF-8"}}

      true ->
        {:ok, prompt}
    end
  end

  defp do_validate(prompt, mentions, participant, participants, call_variables, opts)
       when is_binary(prompt) and is_list(mentions) and is_map(participant) do
    flow_key = Map.get(participant, :flow_key, "<unknown>")

    with {:ok, _prompt} <-
           do_validate(prompt, [], participant, participants, call_variables, opts) do
      literals = PromptMarkdown.literal_ranges(prompt)
      base = ["participants", flow_key, "prompt_mentions"]

      with :ok <- PromptMentionRanges.validate(prompt, mentions, literals, base),
           :ok <-
             PromptMentionTargets.validate(
               mentions,
               participant,
               participants,
               call_variables,
               base
             ),
           :ok <- validate_effective(mentions, participant, base, opts),
           {:ok, resolved} <- substitute(prompt, mentions, opts) do
        if byte_size(resolved) <= @max_prompt_bytes do
          {:ok, resolved}
        else
          {:error,
           {["participants", flow_key, "prompt"],
            "must be at most #{@max_prompt_bytes} bytes when resolved"}}
        end
      end
    end
  end

  defp do_validate(_prompt, _mentions, participant, _participants, _call_variables, _opts) do
    flow_key =
      if is_map(participant), do: Map.get(participant, :flow_key, "<unknown>"), else: "<unknown>"

    {:error, {["participants", flow_key, "prompt"], "is not a validated prompt"}}
  end

  defp validate_effective(mentions, participant, base, opts) do
    case Keyword.fetch(opts, :effective_tools) do
      :error ->
        :ok

      {:ok, effective} when is_map(effective) ->
        mentions
        |> Enum.with_index()
        |> Enum.reduce_while(:ok, fn {mention, index}, :ok ->
          path = base ++ [Integer.to_string(index)]

          case validate_effective_one(mention, participant, effective, path) do
            :ok -> {:cont, :ok}
            {:error, _} = error -> {:halt, error}
          end
        end)
    end
  end

  defp validate_effective_one(%{kind: :tool} = mention, _participant, effective, path) do
    tool_ref = Map.get(mention, :tool_ref)
    target = Map.get(mention, :target)

    case Map.fetch(effective, tool_ref) do
      :error ->
        {:error, {path, "must reference an enabled tool"}}

      {:ok, binding} when is_map(binding) ->
        if effective_identity_matches?(binding, target) and type_matches?(binding, target) do
          :ok
        else
          {:error, {path, "must reference an enabled tool"}}
        end

      _other ->
        {:error, {path, "must reference an enabled tool"}}
    end
  end

  defp validate_effective_one(_mention, _participant, _effective, _path), do: :ok

  defp type_matches?(%{type: binding_type}, %{type: target_type}) do
    binding_type == target_type
  end

  defp type_matches?(_binding, _target), do: false

  defp effective_identity_matches?(%{type: :participant_transfer}, %{type: :participant_transfer}),
       do: true

  defp effective_identity_matches?(%{type: :call_variable, tool: a}, %{
         type: :call_variable,
         tool: b
       }),
       do: a == b

  defp effective_identity_matches?(%{type: type, tool: a}, %{type: type, tool: b})
       when type in [:host, :platform],
       do: a == b

  defp effective_identity_matches?(
         %{type: :mcp, integration: i1, tool: t1},
         %{type: :mcp, integration: i2, tool: t2}
       ),
       do: i1 == i2 and t1 == t2

  defp effective_identity_matches?(_binding, _target), do: false

  defp substitute(prompt, mentions, opts) when is_binary(prompt) and is_list(mentions) do
    sorted = Enum.sort_by(mentions, & &1.start)
    size = byte_size(prompt)
    effective = Keyword.get(opts, :effective_tools, %{})

    {parts, cursor} =
      Enum.reduce(sorted, {[], 0}, fn mention, {parts, cursor} ->
        literal = :binary.part(prompt, cursor, mention.start - cursor)

        replacement =
          case mention do
            %{kind: :participant, participant_ref: ref} when is_binary(ref) ->
              ref

            %{kind: :variable, section: section, field: field}
            when is_binary(section) and is_binary(field) ->
              PromptVariable.compiled_reference(section, field)

            %{kind: :tool, tool_ref: ref} when is_binary(ref) ->
              case Map.fetch(effective, ref) do
                {:ok, %{name: name}} when is_binary(name) -> name
                _ -> ref
              end

            _ ->
              ""
          end

        {[replacement | [literal | parts]], mention.end}
      end)

    tail = :binary.part(prompt, cursor, size - cursor)
    {:ok, IO.iodata_to_binary(Enum.reverse([tail | parts]))}
  end

  defp invalid(path, reason),
    do: FlowValidation.invalid(@validate_code, @validate_message, path, reason)

  defp resolve_invalid(path, reason),
    do: FlowValidation.invalid(@resolve_code, @resolve_message, path, reason)
end
