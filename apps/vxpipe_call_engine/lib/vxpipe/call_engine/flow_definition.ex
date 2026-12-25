defmodule Vxpipe.CallEngine.FlowDefinition do
  @moduledoc """
  A validated, versioned flow of reusable call behavior.
  """

  alias Vxpipe.CallEngine.Flow.{
    CallVariables,
    Capabilities,
    CapabilityRequirements,
    Direction,
    MediaPolicy,
    Participant,
    ParticipantKeySequence,
    TransferPolicy,
    TransferTurnControl,
    ToolVisibility,
    WaitSounds
  }

  alias Vxpipe.CallEngine.Flow.PromptMentions
  alias Vxpipe.CallEngine.FlowValidation

  @schema_version "20261128.01"
  @fields [
    :dtmf,
    :schema_version,
    :name,
    :entry_caller,
    :entry_receiver,
    :incoming_call,
    :outgoing_call,
    :defaults,
    :conversation_languages,
    :wait_sounds,
    :media_policy,
    :call_variables,
    :participants,
    :participant_key_sequence,
    :transfer_policy,
    :tool_visibility,
    :tool_visibility_overrides,
    :limits
  ]

  @enforce_keys [
    :resource_id,
    :revision,
    :schema_version,
    :name,
    :entry_caller,
    :entry_receiver,
    :default_model_type,
    :default_capabilities,
    :media_policy,
    :call_variables,
    :participants,
    :transfer_policy,
    :tool_visibility,
    :max_duration_ms
  ]
  defstruct @enforce_keys ++
              [
                dtmf_source: :media_stream,
                wait_sounds: %WaitSounds{},
                direction: :incoming,
                phone_handler: nil,
                ring_timeout_ms: nil,
                conversation_languages: nil,
                participant_key_sequence: nil
              ]

  @type t :: %__MODULE__{
          resource_id: String.t(),
          revision: pos_integer(),
          schema_version: String.t(),
          name: nil | String.t(),
          entry_caller: String.t(),
          entry_receiver: String.t(),
          direction: :incoming | :outgoing,
          phone_handler: Vxpipe.CallEngine.Flow.PhoneHandler.t() | nil,
          ring_timeout_ms: nil | pos_integer(),
          default_model_type: :llm | :speech_to_speech,
          default_capabilities: Capabilities.t(),
          conversation_languages: nil | [String.t()],
          dtmf_source: :media_stream,
          wait_sounds: WaitSounds.t(),
          media_policy: MediaPolicy.t(),
          call_variables: CallVariables.t(),
          participants: %{String.t() => Participant.t()},
          participant_key_sequence: nil | non_neg_integer(),
          transfer_policy: TransferPolicy.t(),
          tool_visibility: ToolVisibility.t(),
          max_duration_ms: nil | pos_integer()
        }

  def model_issues(%__MODULE__{} = flow_definition) do
    CapabilityRequirements.missing_models(flow_definition) ++
      TransferTurnControl.issues(flow_definition)
  end

  @doc false
  def source_fields, do: @fields -- [:entry_caller, :entry_receiver]

  @spec schema_version() :: String.t()
  def schema_version, do: @schema_version

  @spec supported_schema_version?(term()) :: boolean()
  def supported_schema_version?(version), do: version == @schema_version

  @spec guardrails_supported?(term()) :: boolean()
  def guardrails_supported?(version), do: version == @schema_version

  @spec decisions_supported?(term()) :: boolean()
  def decisions_supported?(version), do: version == @schema_version

  @spec new(map(), keyword()) :: {:ok, t()} | {:error, Vxpipe.CallEngine.Error.t()}
  def new(value, options) when is_list(options) do
    code = :invalid_flow
    message = "The flow is invalid."

    with {:ok, resource_id_input} <- trusted_option(options, :resource_id, code, message),
         {:ok, resource_id} <-
           FlowValidation.identifier(resource_id_input, code, message, ["resource_id"]),
         {:ok, revision_input} <- trusted_option(options, :revision, code, message),
         {:ok, revision} <-
           FlowValidation.positive_integer(revision_input, code, message, ["revision"]),
         :ok <- validate_source_schema(value, code, message),
         {:ok, input} <- FlowValidation.normalize_map(value, @fields, code, message, []),
         {:ok, name} <- optional_name(input, code, message),
         {:ok, direction} <- Direction.new(input),
         {:ok, model_type, defaults} <- defaults(Map.get(input, :defaults, %{}), code, message),
         {:ok, dtmf_source} <- dtmf_source(input, code, message),
         {:ok, wait_sounds} <- WaitSounds.from_optional(Map.fetch(input, :wait_sounds)),
         {:ok, media_policy} <-
           MediaPolicy.from_call(Map.fetch(input, :media_policy)),
         {:ok, call_variables} <- CallVariables.new(Map.get(input, :call_variables, %{})),
         {:ok, participants_input} <-
           FlowValidation.fetch(input, :participants, code, message, []),
         {:ok, parsed} <- participants(participants_input, direction),
         {entry, participants} = Map.split(parsed, ["__entry__"]),
         {:ok, sequence} <-
           ParticipantKeySequence.from_optional(
             Map.fetch(input, :participant_key_sequence),
             participants
           ),
         :ok <- unique_participant_names(participants),
         :ok <- Direction.validate(direction, participants),
         model_defaults = %{default_capabilities: defaults, default_model_type: model_type},
         :ok <- validate_event_modes(model_defaults, participants, code, message),
         :ok <-
           Vxpipe.CallEngine.Flow.KeypadAction.validate(parsed, call_variables.sections),
         {:ok, participants} <-
           Vxpipe.CallEngine.Flow.BriefingTemplate.compile_participants(
             participants,
             call_variables.sections
           ),
         :ok <- validate_transfers(participants, code, message),
         :ok <- PromptMentions.validate_flow(participants, call_variables, model_defaults),
         :ok <- validate_media_policies(media_policy, participants),
         {:ok, transfer_policy} <-
           TransferPolicy.new(Map.get(input, :transfer_policy), direction, participants),
         :ok <- validate_variable_permissions(participants, call_variables, code, message),
         :ok <- Vxpipe.CallEngine.Flow.DataRequest.validate(participants, call_variables.sections),
         :ok <- validate_dial_destinations(participants, call_variables, code, message),
         {:ok, tool_visibility} <-
           ToolVisibility.new(
             Map.get(input, :tool_visibility, "hidden"),
             Map.get(input, :tool_visibility_overrides, %{}),
             participants
           ),
         {:ok, max_duration_ms} <- limits(Map.get(input, :limits, %{}), code, message),
         {:ok, conversation_languages} <- conversation_languages(input, code, message) do
      {:ok,
       %__MODULE__{
         resource_id: resource_id,
         revision: revision,
         schema_version: @schema_version,
         name: name,
         entry_caller: direction.caller,
         entry_receiver: direction.handled_by,
         direction: direction.kind,
         phone_handler: direction.phone_handler,
         ring_timeout_ms: direction.ring_timeout_ms,
         default_model_type: model_type,
         default_capabilities: defaults,
         conversation_languages: conversation_languages,
         dtmf_source: dtmf_source,
         wait_sounds: wait_sounds,
         media_policy: media_policy,
         call_variables: call_variables,
         participants: Map.merge(entry, participants),
         participant_key_sequence: sequence,
         transfer_policy: transfer_policy,
         tool_visibility: tool_visibility,
         max_duration_ms: max_duration_ms
       }}
    end
  end

  @spec from_json(binary(), keyword()) :: {:ok, t()} | {:error, Vxpipe.CallEngine.Error.t()}
  def from_json(json, options) when is_binary(json) and is_list(options) do
    case JSON.decode(json) do
      {:ok, value} -> new(value, options)
      {:error, _reason} -> invalid([], "must be valid JSON")
    end
  end

  defp trusted_option(options, key, code, message) do
    case Keyword.fetch(options, key) do
      {:ok, value} -> {:ok, value}
      :error -> FlowValidation.invalid(code, message, [Atom.to_string(key)], "is required")
    end
  end

  defp validate_source_schema(value, code, message) do
    fields =
      if is_map(value), do: Map.take(value, [:schema_version, "schema_version"]), else: value

    with {:ok, fields} <-
           FlowValidation.normalize_map(fields, [:schema_version], code, message, []),
         {:ok, version} <- FlowValidation.fetch(fields, :schema_version, code, message, []) do
      validate_schema(version, code, message)
    end
  end

  defp validate_schema(@schema_version, _code, _message), do: :ok

  defp validate_schema(_value, code, message) do
    FlowValidation.invalid(
      code,
      message,
      ["schema_version"],
      "must be #{@schema_version}"
    )
  end

  defp dtmf_source(%{dtmf: value}, code, message) do
    with {:ok, input} <- FlowValidation.normalize_map(value, [:source], code, message, ["dtmf"]),
         {:ok, source} <- FlowValidation.fetch(input, :source, code, message, ["dtmf"]) do
      FlowValidation.enum(source, [media_stream: "media_stream"], code, message, [
        "dtmf",
        "source"
      ])
    end
  end

  defp dtmf_source(_input, _code, _message), do: {:ok, :media_stream}

  defp optional_name(input, code, message) do
    FlowValidation.optional_string(
      Map.get(input, :name),
      code,
      message,
      ["name"],
      maximum: 256
    )
  end

  defp defaults(value, code, message) do
    with {:ok, input} <-
           FlowValidation.normalize_map(value, [:model_type, :capabilities], code, message, [
             "defaults"
           ]),
         {:ok, type} <- FlowValidation.fetch(input, :model_type, code, message, ["defaults"]),
         {:ok, model_type} <-
           FlowValidation.enum(
             type,
             [llm: "llm", speech_to_speech: "speech_to_speech"],
             code,
             message,
             ["defaults", "model_type"]
           ),
         {:ok, capabilities} <-
           Capabilities.new(Map.get(input, :capabilities, %{}), ["defaults", "capabilities"],
             decisions?: true
           ) do
      {:ok, model_type, capabilities}
    end
  end

  defp participants(value, direction) when is_map(value) and map_size(value) > 0 do
    Enum.reduce_while(value, {:ok, %{}}, fn
      {key, participant_input}, {:ok, participants} when is_binary(key) ->
        case Participant.new(
               key,
               participant_input,
               Direction.participant_options(direction, key)
             ) do
          {:ok, participant} -> {:cont, {:ok, Map.put(participants, key, participant)}}
          {:error, _error} = error -> {:halt, error}
        end

      {_key, _participant_input}, _acc ->
        {:halt, invalid(["participants", "<invalid-key>"], "participant names must be strings")}
    end)
  end

  defp participants(_value, _direction) do
    invalid(["participants"], "must be a non-empty object")
  end

  defp unique_participant_names(participants) do
    duplicates =
      participants
      |> Enum.group_by(fn {key, participant} -> participant.name || key end)
      |> Enum.flat_map(fn
        {_name, [_]} -> []
        {_name, conflicts} -> for {key, %{name: name}} <- conflicts, name != nil, do: key
      end)

    case Enum.min(duplicates, fn -> nil end) do
      nil -> :ok
      key -> invalid(["participants", key, "name"], "must be unique within the flow")
    end
  end

  defp limits(value, code, message) do
    with {:ok, input} <-
           FlowValidation.normalize_map(value, [:max_duration_ms], code, message, ["limits"]),
         {:ok, duration} <- duration(input, code, message) do
      {:ok, duration}
    end
  end

  defp validate_transfers(participants, code, message) do
    participants
    |> Enum.sort_by(fn {flow_key, _participant} -> flow_key end)
    |> Enum.reduce_while(:ok, fn {_flow_key, participant}, :ok ->
      case validate_transfer_targets(participant, participants, code, message) do
        :ok -> {:cont, :ok}
        {:error, _error} = error -> {:halt, error}
      end
    end)
  end

  defp validate_event_modes(defaults, participants, code, message) do
    participants
    |> Enum.sort_by(fn {flow_key, _participant} -> flow_key end)
    |> Enum.reduce_while(:ok, fn {_key, participant}, :ok ->
      case validate_participant_event_modes(participant, defaults, code, message) do
        :ok -> {:cont, :ok}
        {:error, _error} = error -> {:halt, error}
      end
    end)
  end

  defp validate_participant_event_modes(participant, defaults, code, message) do
    mode = CapabilityRequirements.model_type(participant, defaults)

    case CapabilityRequirements.unsupported_guardrail_event(participant, mode) do
      nil ->
        :ok

      event ->
        FlowValidation.invalid(
          code,
          message,
          ["participants", participant.flow_key, "guardrails", Atom.to_string(event)],
          "is not supported for speech-to-speech"
        )
    end
  end

  defp validate_media_policies(media_policy, participants) do
    with :ok <- MediaPolicy.validate_references(media_policy, participants, ["media_policy"]) do
      Enum.reduce_while(participants, :ok, fn {flow_key, participant}, :ok ->
        case MediaPolicy.validate_references(
               participant.while_present,
               participants,
               ["participants", flow_key, "while_present"]
             ) do
          :ok -> {:cont, :ok}
          {:error, _error} = error -> {:halt, error}
        end
      end)
    end
  end

  defp validate_transfer_targets(participant, participants, code, message) do
    participant.transfers
    |> Enum.with_index()
    |> Enum.reduce_while(:ok, fn {target, index}, :ok ->
      path = ["participants", participant.flow_key, "transfers", Integer.to_string(index)]

      result =
        case Map.fetch(participants, target) do
          :error ->
            FlowValidation.invalid(code, message, path, "must reference a participant")

          {:ok, _destination} when target == participant.flow_key ->
            FlowValidation.invalid(
              code,
              message,
              path,
              "must reference another participant"
            )

          {:ok, destination} ->
            if Participant.transfer_destination?(destination) do
              :ok
            else
              FlowValidation.invalid(
                code,
                message,
                path,
                "must reference an agent or transfer-admission human participant"
              )
            end
        end

      case result do
        :ok -> {:cont, :ok}
        {:error, _error} = error -> {:halt, error}
      end
    end)
  end

  defp validate_variable_permissions(participants, call_variables, code, message) do
    Enum.reduce_while(participants, :ok, fn {_key, participant}, :ok ->
      result =
        Enum.reduce_while(
          participant.variable_permissions.grants,
          :ok,
          fn {section, _grant}, :ok ->
            if Map.has_key?(call_variables.sections, section) do
              {:cont, :ok}
            else
              {:halt,
               FlowValidation.invalid(
                 code,
                 message,
                 [
                   "participants",
                   participant.flow_key,
                   "variable_permissions",
                   section
                 ],
                 "must reference a declared Call Variables section"
               )}
            end
          end
        )

      case result do
        :ok -> {:cont, :ok}
        {:error, _error} = error -> {:halt, error}
      end
    end)
  end

  defp validate_dial_destinations(participants, call_variables, code, message) do
    participants
    |> Enum.sort_by(fn {flow_key, _participant} -> flow_key end)
    |> Enum.reduce_while(:ok, fn {_key, participant}, :ok ->
      case validate_dial_destination(participant, participants, call_variables, code, message) do
        :ok -> {:cont, :ok}
        {:error, _error} = error -> {:halt, error}
      end
    end)
  end

  defp validate_dial_destination(
         %Participant{
           connection: %Vxpipe.CallEngine.Flow.ConnectionIntent{
             number_from_variable: %Vxpipe.CallEngine.Flow.NumberFromVariable{} = source
           }
         } = participant,
         participants,
         call_variables,
         code,
         message
       ) do
    path = ["participants", participant.flow_key, "connection", "number_from_variable"]

    with {:ok, section} <-
           fetch_dial_section(call_variables, source.section, code, message, path),
         :ok <- string_dial_variable(section.schema, source.variable, code, message, path),
         :ok <- protected_dial_section(participants, source.section, code, message) do
      :ok
    end
  end

  defp validate_dial_destination(
         %Participant{},
         _participants,
         _call_variables,
         _code,
         _message
       ),
       do: :ok

  defp fetch_dial_section(call_variables, section_name, code, message, path) do
    case Map.fetch(call_variables.sections, section_name) do
      {:ok, section} ->
        {:ok, section}

      :error ->
        FlowValidation.invalid(
          code,
          message,
          path ++ ["section"],
          "must reference a declared Call Variables section"
        )
    end
  end

  defp string_dial_variable(schema, variable, code, message, path) do
    case schema |> Map.get("properties", %{}) |> Map.fetch(variable) do
      {:ok, variable_schema} ->
        if string_compatible_schema?(variable_schema) do
          :ok
        else
          FlowValidation.invalid(
            code,
            message,
            path ++ ["variable"],
            "must reference a string-compatible Call Variable"
          )
        end

      :error ->
        FlowValidation.invalid(
          code,
          message,
          path ++ ["variable"],
          "must reference a declared Call Variable"
        )
    end
  end

  defp string_compatible_schema?(%{"type" => "string"}), do: true

  defp string_compatible_schema?(%{"type" => types}) when is_list(types),
    do: "string" in types

  defp string_compatible_schema?(_schema), do: false

  defp protected_dial_section(participants, section, code, message) do
    participants
    |> Enum.sort_by(fn {flow_key, _participant} -> flow_key end)
    |> Enum.find(fn {_flow_key, participant} ->
      participant.kind == :agent and
        Map.get(participant.variable_permissions.grants, section) == :read_write
    end)
    |> case do
      nil ->
        :ok

      {flow_key, _participant} ->
        FlowValidation.invalid(
          code,
          message,
          ["participants", flow_key, "variable_permissions", section],
          "must not grant write access to a dial-routing section"
        )
    end
  end

  defp conversation_languages(input, code, message) do
    case Map.fetch(input, :conversation_languages) do
      :error ->
        {:ok, nil}

      {:ok, values} ->
        case Vxpipe.CallEngine.Speech.ConversationLanguages.validate(values) do
          {:ok, tags} when is_list(tags) ->
            {:ok, tags}

          _ ->
            FlowValidation.invalid(
              code,
              message,
              ["conversation_languages"],
              "must list distinct supported language tags"
            )
        end
    end
  end

  defp duration(input, code, message) do
    case Map.fetch(input, :max_duration_ms) do
      :error ->
        {:ok, nil}

      {:ok, value} when is_integer(value) and value >= 1_000 and value <= 86_400_000 ->
        {:ok, value}

      {:ok, _value} ->
        FlowValidation.invalid(
          code,
          message,
          ["limits", "max_duration_ms"],
          "must be between 1000 and 86400000"
        )
    end
  end

  defp invalid(path, reason) do
    FlowValidation.invalid(
      :invalid_flow,
      "The flow is invalid.",
      path,
      reason
    )
  end
end
