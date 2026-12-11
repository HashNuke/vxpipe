defmodule Vxpipe.CallEngine.Flow.Participant do
  @moduledoc false

  alias Vxpipe.CallEngine.Flow.{
    Capabilities,
    ConnectionIntent,
    Guardrails,
    MediaPolicy,
    ToolSelection,
    TransferHistory,
    VariablePermissions
  }

  alias Vxpipe.CallEngine.FlowValidation
  alias Vxpipe.CallEngine.Flow.PromptMentions

  @entry_fields [:type, :wait_for_key_ms, :on_no_key, :keypad_actions, :while_present]
  @all_fields [
    :wait_for_key_ms,
    :on_no_key,
    :name,
    :type,
    :keypad_actions,
    :description,
    :connection,
    :transfer_notice,
    :prompt,
    :prompt_mentions,
    :first_message,
    :model_type,
    :capabilities,
    :while_present,
    :tools,
    :transfers,
    :transfer_history,
    :variable_permissions,
    :guardrails
  ]
  @human_fields [
    :name,
    :type,
    :keypad_actions,
    :description,
    :connection,
    :transfer_notice,
    :capabilities,
    :while_present
  ]
  @agent_fields [
    :name,
    :type,
    :keypad_actions,
    :description,
    :prompt,
    :prompt_mentions,
    :first_message,
    :model_type,
    :capabilities,
    :while_present,
    :tools,
    :transfers,
    :transfer_history,
    :variable_permissions,
    :guardrails
  ]

  @enforce_keys [
    :flow_key,
    :kind,
    :description,
    :connection,
    :transfer_notice,
    :prompt,
    :first_message,
    :first_message_text,
    :capabilities,
    :while_present,
    :tools,
    :transfers,
    :transfer_history,
    :variable_permissions
  ]
  defstruct @enforce_keys ++
              [
                briefing_template: nil,
                keypad_actions: [],
                wait_for_key_ms: nil,
                on_no_key: nil,
                name: nil,
                prompt_mentions: [],
                model_type: nil,
                guardrails: %Guardrails{}
              ]

  @type t :: %__MODULE__{
          flow_key: String.t(),
          kind: :human | :agent | :entry,
          wait_for_key_ms: nil | 1000..30000,
          on_no_key: nil | :handoff | :hangup,
          name: nil | String.t(),
          prompt_mentions: [map()],
          model_type: nil | :llm | :speech_to_speech,
          description: nil | String.t(),
          connection: nil | ConnectionIntent.t(),
          transfer_notice: nil | String.t(),
          prompt: nil | String.t(),
          first_message: nil | :wait_for_input | :generated | :fixed,
          first_message_text: nil | String.t(),
          capabilities: Capabilities.t(),
          while_present: MediaPolicy.t(),
          tools: %{optional(String.t()) => ToolSelection.t()},
          briefing_template: nil | Solid.Template.t(),
          keypad_actions: [Vxpipe.CallEngine.Flow.KeypadAction.t()],
          transfers: [String.t()],
          transfer_history: nil | TransferHistory.t(),
          variable_permissions: VariablePermissions.t(),
          guardrails: Guardrails.t()
        }

  def new(flow_key, value, options \\ []) do
    code = :invalid_flow
    message = "The flow is invalid."
    path = ["participants", flow_key]

    fields =
      if Keyword.get(options, :inherit_entry_settings?),
        do: @all_fields -- [:capabilities, :model_type, :while_present],
        else: @all_fields

    fields =
      if Keyword.get(options, :names?), do: fields, else: fields -- [:name, :prompt_mentions]

    with {:ok, flow_key} <-
           FlowValidation.identifier(flow_key, code, message, path),
         :ok <- validate_author_key(flow_key, options, code, message, path),
         {:ok, input} <-
           FlowValidation.normalize_map(value, fields, code, message, path),
         {:ok, type_input} <- FlowValidation.fetch(input, :type, code, message, path),
         {:ok, kind} <-
           FlowValidation.enum(
             type_input,
             participant_types(flow_key),
             code,
             message,
             path ++ ["type"]
           ),
         :ok <- reject_kind_fields(input, kind, code, message, path),
         {:ok, actions} <-
           Vxpipe.CallEngine.Flow.KeypadAction.parse(
             Map.get(input, :keypad_actions, %{}),
             kind,
             flow_key,
             path ++ ["keypad_actions"]
           ),
         {:ok, name} <- participant_name(input, path),
         {:ok, description} <- optional_description(input, code, message, path),
         {:ok, capabilities} <-
           Capabilities.new(Map.get(input, :capabilities, %{}), path ++ ["capabilities"]),
         {:ok, model_type} <- model_type(input, capabilities, code, message, path),
         {:ok, while_present} <-
           MediaPolicy.from_participant(
             kind,
             Map.fetch(input, :while_present),
             path ++ ["while_present"]
           ),
         {:ok, attributes} <- kind_attributes(kind, input, code, message, path, options, actions) do
      {:ok,
       struct!(
         __MODULE__,
         Map.merge(attributes, %{
           flow_key: flow_key,
           kind: kind,
           keypad_actions: actions,
           name: name,
           model_type: model_type,
           description: description,
           capabilities: capabilities,
           while_present: while_present
         })
       )}
    end
  end

  def transfer_destination?(%__MODULE__{kind: :agent}), do: true

  def transfer_destination?(%__MODULE__{
        kind: :human,
        connection: %ConnectionIntent{admission: :transfer} = connection
      }) do
    case connection do
      %{service: :web, mode: :receive} -> true
      %{service: service, mode: :dial} when is_binary(service) -> true
      _ -> false
    end
  end

  def transfer_destination?(_participant), do: false

  defp participant_types("__entry__"), do: [entry: "entry"]
  defp participant_types(_key), do: [human: "human", agent: "agent"]

  defp validate_author_key("__entry__", options, code, message, path) do
    if Keyword.get(options, :entry?, true),
      do: :ok,
      else: FlowValidation.invalid(code, message, path, "is reserved")
  end

  defp validate_author_key(key, _options, code, message, path) do
    if String.starts_with?(key, "__") and String.ends_with?(key, "__") do
      FlowValidation.invalid(code, message, path, "keys starting and ending with __ are reserved")
    else
      :ok
    end
  end

  defp model_type(%{model_type: value}, capabilities, code, message, path) do
    with {:ok, mode} <-
           FlowValidation.enum(
             value,
             [llm: "llm", speech_to_speech: "speech_to_speech"],
             code,
             message,
             path ++ ["model_type"]
           ) do
      case Enum.find(excluded_model_kinds(mode), &Capabilities.ref(capabilities, &1)) do
        nil ->
          {:ok, mode}

        kind ->
          FlowValidation.invalid(
            code,
            message,
            path ++ ["capabilities", Atom.to_string(kind)],
            "is incompatible with model_type"
          )
      end
    end
  end

  defp model_type(_input, _capabilities, _code, _message, _path), do: {:ok, nil}

  def excluded_model_kinds(:llm), do: [:speech_to_speech, :output_speech_to_text]
  def excluded_model_kinds(:speech_to_speech), do: [:model_inference, :text_to_speech]
  def excluded_model_kinds(nil), do: []

  @doc "Returns the authored agent or derived Entry transfer allowlist. Humans have no allowlist."
  @spec transfer_allowlist(t() | Vxpipe.CallEngine.ResolvedCallPlan.Participant.t()) ::
          [String.t()] | nil
  def transfer_allowlist(%{kind: kind, transfers: targets}) when kind in [:agent, :entry],
    do: targets

  def transfer_allowlist(%{kind: :human}), do: nil

  defp kind_fields(:entry), do: @entry_fields
  defp kind_fields(:human), do: @human_fields
  defp kind_fields(:agent), do: @agent_fields

  defp reject_kind_fields(input, kind, code, message, path) do
    allowed = kind_fields(kind)

    case Enum.find(Map.keys(input), &(&1 not in allowed)) do
      nil ->
        :ok

      field ->
        FlowValidation.invalid(
          code,
          message,
          path ++ [Atom.to_string(field)],
          "is not supported for this participant type"
        )
    end
  end

  defp participant_name(%{name: name}, path) do
    if FlowValidation.valid_participant_name?(name) do
      {:ok, name}
    else
      FlowValidation.invalid(
        :invalid_flow,
        "The flow is invalid.",
        path ++ ["name"],
        "must be a trimmed, single-line NFC name of at most 128 bytes"
      )
    end
  end

  defp participant_name(_input, _path), do: {:ok, nil}

  defp optional_description(input, code, message, path) do
    FlowValidation.optional_string(
      Map.get(input, :description),
      code,
      message,
      path ++ ["description"],
      maximum: 1_024
    )
  end

  defp kind_attributes(:entry, input, _code, _message, path, options, actions) do
    with {:ok, settings} <- Vxpipe.CallEngine.Flow.EntrySettings.parse(input, actions, path) do
      targets =
        List.wrap(Keyword.get(options, :entry_receiver)) ++ Enum.map(actions, & &1.participant)

      {:ok,
       Map.merge(settings, %{
         connection: nil,
         transfer_notice: nil,
         prompt: nil,
         first_message: nil,
         first_message_text: nil,
         tools: %{},
         transfers: Enum.uniq(targets),
         transfer_history: nil,
         variable_permissions: %VariablePermissions{}
       })}
    end
  end

  defp kind_attributes(:human, input, code, message, path, options, _actions) do
    with {:ok, connection_input} <-
           FlowValidation.fetch(input, :connection, code, message, path),
         {:ok, connection} <-
           ConnectionIntent.new(connection_input, path ++ ["connection"], options),
         {:ok, transfer_notice} <-
           FlowValidation.optional_string(
             Map.get(input, :transfer_notice),
             code,
             message,
             path ++ ["transfer_notice"],
             maximum: 4_096
           ) do
      {:ok,
       %{
         connection: connection,
         transfer_notice: transfer_notice,
         prompt: nil,
         first_message: nil,
         first_message_text: nil,
         tools: %{},
         transfers: [],
         transfer_history: nil,
         variable_permissions: %VariablePermissions{},
         guardrails: %Guardrails{},
         prompt_mentions: []
       }}
    end
  end

  defp kind_attributes(:agent, input, code, message, path, options, _actions) do
    with {:ok, prompt_input} <- FlowValidation.fetch(input, :prompt, code, message, path),
         {:ok, prompt} <-
           FlowValidation.string(prompt_input, code, message, path ++ ["prompt"], maximum: 32_768),
         {:ok, prompt_mentions} <-
           PromptMentions.parse(Map.get(input, :prompt_mentions, []), path ++ ["prompt_mentions"]),
         {:ok, first_message, first_message_text} <-
           first_message(
             Map.get(input, :first_message, %{
               "mode" => Keyword.get(options, :first_message_default, "wait_for_input")
             }),
             code,
             message,
             path
           ),
         {:ok, tools} <- tools(Map.get(input, :tools, %{}), code, message, path),
         {:ok, transfers} <- transfers(Map.get(input, :transfers, []), code, message, path),
         {:ok, transfer_history} <-
           TransferHistory.new(Map.get(input, :transfer_history), path ++ ["transfer_history"]),
         {:ok, variable_permissions} <-
           VariablePermissions.new(
             Map.get(input, :variable_permissions, %{}),
             path ++ ["variable_permissions"]
           ),
         {:ok, guardrails} <- guardrails(input, code, message, path, options) do
      {:ok,
       %{
         connection: nil,
         transfer_notice: nil,
         prompt: prompt,
         first_message: first_message,
         first_message_text: first_message_text,
         tools: tools,
         transfers: transfers,
         transfer_history: transfer_history,
         variable_permissions: variable_permissions,
         guardrails: guardrails,
         prompt_mentions: prompt_mentions
       }}
    end
  end

  defp guardrails(input, code, message, path, options) do
    cond do
      Keyword.get(options, :guardrails?, false) ->
        Guardrails.new(Map.get(input, :guardrails), path ++ ["guardrails"])

      Map.has_key?(input, :guardrails) ->
        FlowValidation.invalid(
          code,
          message,
          path ++ ["guardrails"],
          "is not supported in this schema version"
        )

      true ->
        {:ok, %Guardrails{}}
    end
  end

  defp first_message(value, code, message, path) do
    first_path = path ++ ["first_message"]

    with {:ok, input} <-
           FlowValidation.normalize_map(value, [:mode, :text], code, message, first_path),
         {:ok, mode_input} <- FlowValidation.fetch(input, :mode, code, message, first_path),
         {:ok, mode} <-
           FlowValidation.enum(
             mode_input,
             [
               wait_for_input: "wait_for_input",
               generated: "agent_speaks_first",
               fixed: "fixed_text",
               generated: "generated",
               fixed: "fixed"
             ],
             code,
             message,
             first_path ++ ["mode"]
           ) do
      first_message_text(mode, input, code, message, first_path)
    end
  end

  defp first_message_text(:fixed, input, code, message, path) do
    with {:ok, text_input} <- FlowValidation.fetch(input, :text, code, message, path),
         {:ok, text} <-
           FlowValidation.string(text_input, code, message, path ++ ["text"], maximum: 4_096) do
      {:ok, :fixed, text}
    end
  end

  defp first_message_text(mode, input, code, message, path) do
    if Map.has_key?(input, :text) do
      FlowValidation.invalid(
        code,
        message,
        path ++ ["text"],
        "is only supported in fixed_text mode"
      )
    else
      {:ok, mode, nil}
    end
  end

  defp tools(value, _code, _message, path) when is_map(value) do
    Enum.reduce_while(value, {:ok, %{}}, fn {name, definition}, {:ok, tools} ->
      tool_path = path ++ ["tools", if(is_binary(name), do: name, else: "<invalid-key>")]

      case ToolSelection.new(name, definition, tool_path) do
        {:ok, selection} -> {:cont, {:ok, Map.put(tools, selection.name, selection)}}
        {:error, _error} = error -> {:halt, error}
      end
    end)
  end

  defp tools(_value, code, message, path) do
    FlowValidation.invalid(code, message, path ++ ["tools"], "must be an object")
  end

  defp transfers(value, code, message, path) when is_list(value) do
    value
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, [], MapSet.new()}, fn {target, index}, {:ok, targets, seen} ->
      target_path = path ++ ["transfers", Integer.to_string(index)]

      case FlowValidation.identifier(target, code, message, target_path) do
        {:ok, target} ->
          if MapSet.member?(seen, target) do
            {:halt, FlowValidation.invalid(code, message, target_path, "must not be duplicated")}
          else
            {:cont, {:ok, [target | targets], MapSet.put(seen, target)}}
          end

        {:error, _error} = error ->
          {:halt, error}
      end
    end)
    |> case do
      {:ok, targets, _seen} -> {:ok, Enum.reverse(targets)}
      {:error, _error} = error -> error
    end
  end

  defp transfers(_value, code, message, path) do
    FlowValidation.invalid(
      code,
      message,
      path ++ ["transfers"],
      "must be an array of participant references"
    )
  end
end
