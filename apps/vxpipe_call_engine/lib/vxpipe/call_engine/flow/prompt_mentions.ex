defmodule Vxpipe.CallEngine.Flow.PromptMentions do
  @moduledoc false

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

  @type mention :: %{
          required(:start) => non_neg_integer(),
          required(:end) => pos_integer(),
          required(:text) => String.t(),
          required(:kind) => :participant | :variable,
          optional(:participant_ref) => String.t(),
          optional(:section) => String.t(),
          optional(:field) => String.t()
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
             [:start, :end, :text, :kind, :participant_ref, :section, :field],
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
               :ok <- reject_extra(input, [:section, :field], path) do
            {:ok,
             %{start: start, end: finish, text: text, kind: :participant, participant_ref: ref}}
          end

        :variable ->
          with {:ok, section} <- parse_ref(Map.get(input, :section), path ++ ["section"]),
               {:ok, field} <- parse_field(Map.get(input, :field), path ++ ["field"]),
               :ok <- reject_extra(input, [:participant_ref], path) do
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
  defp parse_kind(:participant, _path), do: {:ok, :participant}
  defp parse_kind(:variable, _path), do: {:ok, :variable}

  defp parse_kind(_value, path) do
    invalid(path, "must be a supported value")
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

  @spec validate_flow(map(), map(), String.t()) :: :ok | {:error, term()}
  def validate_flow(participants, call_variables, schema_version) do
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
                 participant,
                 participants,
                 call_variables
               ) do
            {:ok, _} -> {:cont, :ok}
            {:error, {path, reason}} -> {:halt, invalid(path, reason)}
          end
      end
    end)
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
        case do_validate(prompt, [], participant, participants, call_variables) do
          {:ok, resolved} -> {:ok, resolved}
          {:error, {path, reason}} -> resolve_invalid(path, reason)
        end

      true ->
        case parse(mentions, base) do
          {:ok, parsed} ->
            case do_validate(prompt, parsed, participant, participants, call_variables) do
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

  defp do_validate(prompt, [], participant, _participants, _call_variables)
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

  defp do_validate(prompt, mentions, participant, participants, call_variables)
       when is_binary(prompt) and is_list(mentions) and is_map(participant) do
    flow_key = Map.get(participant, :flow_key, "<unknown>")

    with {:ok, _prompt} <- do_validate(prompt, [], participant, participants, call_variables) do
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
           {:ok, resolved} <- substitute(prompt, mentions) do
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

  defp do_validate(_prompt, _mentions, participant, _participants, _call_variables) do
    flow_key =
      if is_map(participant), do: Map.get(participant, :flow_key, "<unknown>"), else: "<unknown>"

    {:error, {["participants", flow_key, "prompt"], "is not a validated prompt"}}
  end

  defp substitute(prompt, mentions) when is_binary(prompt) and is_list(mentions) do
    sorted = Enum.sort_by(mentions, & &1.start)
    size = byte_size(prompt)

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
