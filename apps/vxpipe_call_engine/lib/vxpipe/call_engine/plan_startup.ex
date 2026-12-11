defmodule Vxpipe.CallEngine.PlanStartup do
  @moduledoc false

  alias Vxpipe.CallEngine.Flow.CapabilityRequirements
  alias Vxpipe.CallEngine.Flow.CapabilitySelection
  alias Vxpipe.CallEngine.Flow.ConnectionIntent
  alias Vxpipe.CallEngine.Flow.OpeningAudio, as: OpeningSource
  alias Vxpipe.CallEngine.ResolvedCallPlan.OpeningAudio
  alias Vxpipe.CallEngine.Command.JoinParticipant
  alias Vxpipe.CallEngine.PlanStartup.AgentActivation, as: AgentActivationOptions
  alias Vxpipe.CallEngine.PlanStartup.{AgentDestination, EntryConnection, HumanDestination}
  alias Vxpipe.CallEngine.PlanStartup.OutputSTTFormat
  alias Vxpipe.CallEngine.PlanStartup.SpeechToSpeechActivation
  alias Vxpipe.CallEngine.OpeningAudio.Settings, as: OpeningAudioSettings
  alias Vxpipe.CallEngine.RemoteMCP.ResolvedTool
  alias Vxpipe.CallEngine.Tool.PlatformCatalog
  alias Vxpipe.CallEngine.Tool.InvocationConfig

  alias Vxpipe.CallEngine.{
    Error,
    CapabilityCatalog,
    Id,
    ResolvedCallPlan,
    SpeechToSpeechRuntime,
    SpeechRuntimeOptions,
    SpeechToTextRuntime,
    TextToSpeechRuntime
  }

  import Vxpipe.CallEngine.PlanStartup.SpeechProviderResolution,
    only: [resolve_provider: 4, usage_provider: 3, unsupported_speech_configuration_reason: 1]

  @model_providers ~w(google zenmux openai deepseek openrouter fireworks mistral fixture)

  @participant_command_timeout_ms 5_000
  @error_code :unsupported_call_plan
  @error_message "The resolved call plan is not supported by this runtime."

  @derive {Inspect, only: [:speech_to_speech]}
  @enforce_keys [
    :caller,
    :caller_command,
    :receiver,
    :receiver_command,
    :agent_activation,
    :speech_to_text_runtimes,
    :text_to_speech,
    :speech_to_speech
  ]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          caller: ResolvedCallPlan.Participant.t(),
          caller_command: JoinParticipant.t(),
          receiver: ResolvedCallPlan.Participant.t(),
          receiver_command: JoinParticipant.t(),
          agent_activation: nil | keyword(),
          speech_to_text_runtimes: %{
            required(String.t()) => nil | SpeechToTextRuntime.t()
          },
          text_to_speech: nil | TextToSpeechRuntime.t(),
          speech_to_speech: nil | SpeechToSpeechRuntime.t()
        }

  @spec validate(ResolvedCallPlan.t(), keyword()) ::
          :ok | {:error, Error.t()}
  def validate(%ResolvedCallPlan{} = plan, options) when is_list(options) do
    with :ok <- current_plan(plan),
         {:ok, entries} <- entries(plan) do
      supported_configuration(entries, options)
    end
  end

  defp supported_configuration(entries, options) do
    with :ok <- supported_model(entries.receiver),
         :ok <- OutputSTTFormat.validate_participant(entries.receiver),
         {:ok, _integrations} <-
           AgentActivationOptions.mcp_integrations(entries.receiver, options) do
      with :ok <-
             (for participant <- [entries.caller, entries.receiver],
                  kind <- [
                    :speech_to_text,
                    :text_to_speech,
                    :speech_to_speech,
                    :output_speech_to_text
                  ],
                  reduce: :ok do
                :ok -> supported_speech(participant, kind, options)
                error -> error
              end) do
        # Decisions is call-wide; validate from the plan via entries' participants' guardrails?
        # The plan is not directly available here, so decisions support is validated
        # in validate_planned_selections/1 and at credential planning time.
        :ok
      end
    end
  end

  defp supported_model(%{kind: :human}), do: :ok

  defp supported_model(%{
         capabilities: %{model_inference: %CapabilitySelection{provider: provider}}
       })
       when provider in @model_providers,
       do: :ok

  defp supported_model(%{capabilities: %{speech_to_speech: %CapabilitySelection{}}}), do: :ok

  defp supported_model(participant),
    do: unsupported_speech_configuration(participant, :model_inference)

  defp supported_speech(participant, kind, options) do
    selection = Map.fetch!(participant.capabilities, kind)

    case selection do
      nil ->
        :ok

      %CapabilitySelection{} = selection ->
        provider_kind = if kind == :output_speech_to_text, do: :speech_to_text, else: kind

        with {:ok, provider} <- CapabilityCatalog.adapter(selection),
             {:ok, _settings} <-
               SpeechRuntimeOptions.resolve(
                 Keyword.get(options, provider_kind),
                 provider,
                 provider_kind
               ) do
          :ok
        else
          _unsupported -> unsupported_speech_configuration(participant, kind)
        end
    end
  end

  def entries(%ResolvedCallPlan{} = plan) do
    with {:ok, caller} <- entry_participant(plan, :entry_caller, plan.entry_caller, :human),
         {:ok, receiver} <-
           entry_participant(plan, :entry_receiver, plan.entry_receiver, [:human, :agent]),
         :ok <- supported_features(plan, caller, receiver),
         {:ok, caller_command} <- participant_command(plan, caller),
         {:ok, receiver_command} <- participant_command(plan, receiver) do
      {:ok,
       %{
         caller: caller,
         receiver: receiver,
         caller_command: caller_command,
         receiver_command: receiver_command
       }}
    end
  end

  def entry_speech(plan, %{caller: caller, receiver: receiver}, options) do
    if receiver.kind == :agent do
      speech_to_text_runtimes(plan, [caller], :closed, options)
    else
      speech_to_text_runtimes(plan, [caller, receiver], opening_admission(plan), options)
    end
  end

  defp opening_admission(%{opening_audio: nil}), do: :open
  defp opening_admission(_plan), do: :closed

  @spec new(ResolvedCallPlan.t(), keyword()) :: {:ok, t()} | {:error, Error.t()}
  def new(%ResolvedCallPlan{} = plan, options) when is_list(options) do
    with :ok <- current_plan(plan),
         {:ok, entries} <- entries(plan),
         %{caller: caller, receiver: receiver} = entries,
         :ok <- OutputSTTFormat.validate_participant(receiver),
         {:ok, activation_options} <- agent_activation_options(plan, receiver, options),
         {:ok, speech_to_text_runtimes} <-
           speech_to_text_runtimes(plan, [caller, receiver], opening_admission(plan), options),
         {:ok, text_to_speech} <- text_to_speech_runtime(plan, receiver, options),
         {:ok, speech_to_speech} <- speech_to_speech_runtime(plan, receiver, options) do
      {:ok,
       %__MODULE__{
         caller: caller,
         caller_command: entries.caller_command,
         receiver: receiver,
         receiver_command: entries.receiver_command,
         agent_activation: activation_options,
         speech_to_text_runtimes: speech_to_text_runtimes,
         text_to_speech: text_to_speech,
         speech_to_speech: speech_to_speech
       }}
    end
  end

  @spec agent_destination(
          ResolvedCallPlan.t(),
          ResolvedCallPlan.Participant.t(),
          keyword()
        ) :: {:ok, AgentDestination.t()} | {:error, Error.t()}
  def agent_destination(
        %ResolvedCallPlan{} = plan,
        %ResolvedCallPlan.Participant{kind: :agent} = participant,
        options
      )
      when is_list(options) do
    options = Keyword.drop(options, [:initial_messages, :transfer_reason])

    with {:ok, activation_options} <- agent_activation_options(plan, participant, options),
         {:ok, text_to_speech} <- text_to_speech_runtime(plan, participant, options),
         {:ok, speech_to_speech} <- speech_to_speech_runtime(plan, participant, options),
         {:ok, command} <- participant_command(plan, participant) do
      {:ok,
       %AgentDestination{
         participant: participant,
         command: command,
         agent_activation: activation_options,
         speech_to_speech: speech_to_speech,
         text_to_speech: text_to_speech
       }}
    end
  end

  def agent_destination(
        %ResolvedCallPlan{},
        %ResolvedCallPlan.Participant{} = participant,
        options
      )
      when is_list(options) do
    unsupported(
      ["participants", participant.flow_key, "type"],
      "must be an agent participant"
    )
  end

  @spec human_destination(
          ResolvedCallPlan.t(),
          ResolvedCallPlan.Participant.t(),
          keyword()
        ) :: {:ok, HumanDestination.t()} | {:error, Error.t()}
  def human_destination(plan, participant, options \\ [])

  def human_destination(
        %ResolvedCallPlan{} = plan,
        %ResolvedCallPlan.Participant{
          kind: :human,
          connection: %ConnectionIntent{
            service: :web,
            mode: :receive,
            admission: :transfer
          }
        } = participant,
        options
      ) do
    build_human_destination(plan, participant, options)
  end

  def human_destination(
        %ResolvedCallPlan{} = plan,
        %ResolvedCallPlan.Participant{
          kind: :human,
          connection: %ConnectionIntent{
            service: service,
            mode: :dial,
            admission: :transfer
          }
        } = participant,
        options
      )
      when is_binary(service) do
    build_human_destination(plan, participant, options)
  end

  def human_destination(
        %ResolvedCallPlan{},
        %ResolvedCallPlan.Participant{} = participant,
        _options
      ) do
    unsupported(
      ["participants", participant.flow_key, "connection"],
      "must be a supported receive/transfer or dial/transfer human participant"
    )
  end

  defp build_human_destination(plan, participant, options) do
    with {:ok, command} <- participant_command(plan, participant),
         {:ok, speech_to_text} <- speech_to_text_runtime(plan, participant, :open, options) do
      {:ok,
       %HumanDestination{
         participant: participant,
         command: command,
         speech_to_text: speech_to_text
       }}
    end
  end

  defp entry_participant(plan, field, flow_key, expected_kinds) do
    expected_kinds = List.wrap(expected_kinds)

    case Map.fetch(plan.participants, flow_key) do
      {:ok, %ResolvedCallPlan.Participant{} = participant} ->
        if participant.kind in expected_kinds,
          do: {:ok, participant},
          else: unsupported_entry(field)

      _missing_or_wrong_kind ->
        unsupported_entry(field)
    end
  end

  defp unsupported_entry(field) do
    unsupported([Atom.to_string(field)], "must resolve to the supported participant type")
  end

  defp supported_features(plan, caller, receiver) do
    with :ok <- EntryConnection.transport(plan),
         :ok <- EntryConnection.caller(plan, caller),
         :ok <- supported_receiver(receiver),
         :ok <- supported_tools(plan),
         :ok <- supported_opening(plan) do
      :ok
    end
  end

  defp supported_opening(%{opening_audio: nil}), do: :ok
  defp supported_opening(%{opening_audio: %OpeningAudio{type: :file_url}}), do: :ok

  defp supported_opening(%{
         opening_audio: %OpeningAudio{type: :text, text_to_speech: %CapabilitySelection{}}
       }),
       do: :ok

  defp supported_opening(plan), do: missing_opening_voice(plan)

  defp missing_opening_voice(plan) do
    path = OpeningSource.voice_path(plan.schema_version)
    unsupported(path, "must select a text-to-speech voice for the opening audio")
  end

  defp supported_receiver(%ResolvedCallPlan.Participant{kind: :agent} = receiver) do
    supported_first_message(receiver)
  end

  defp supported_receiver(%ResolvedCallPlan.Participant{kind: :human} = receiver) do
    EntryConnection.receive_connection(receiver)
  end

  defp supported_first_message(%ResolvedCallPlan.Participant{
         first_message: mode,
         first_message_text: nil
       })
       when mode in [:wait_for_input, :generated],
       do: :ok

  defp supported_first_message(%ResolvedCallPlan.Participant{
         first_message: :fixed,
         first_message_text: text
       })
       when is_binary(text),
       do: :ok

  defp supported_first_message(receiver) do
    unsupported(
      ["participants", receiver.flow_key, "first_message", "mode"],
      "must be a supported first-message mode"
    )
  end

  defp supported_tools(plan) do
    Enum.reduce_while(ResolvedCallPlan.room_participants(plan), :ok, fn {participant_key,
                                                                         participant},
                                                                        :ok ->
      case Enum.find(participant.tools, fn {_name, binding} ->
             not supported_tool_binding?(binding)
           end) do
        nil ->
          {:cont, :ok}

        {name, _binding} ->
          {:halt,
           unsupported(
             ["participants", participant_key, "tools", name],
             "must be a resolved platform, host, or remote MCP tool"
           )}
      end
    end)
  end

  defp supported_tool_binding?(%ResolvedCallPlan.ToolBinding{type: :host, action: action})
       when is_atom(action),
       do: true

  defp supported_tool_binding?(%ResolvedCallPlan.ToolBinding{type: :platform, action: action}),
    do: PlatformCatalog.action?(action)

  defp supported_tool_binding?(%ResolvedCallPlan.ToolBinding{
         type: :mcp,
         remote: %ResolvedTool{}
       }),
       do: true

  defp supported_tool_binding?(%ResolvedCallPlan.ToolBinding{
         type: :participant_transfer,
         transfer: %Vxpipe.CallEngine.Tool.ParticipantTransfer.Binding{}
       }),
       do: true

  defp supported_tool_binding?(_binding), do: false

  defp participant_command(plan, participant) do
    case JoinParticipant.new(
           tenant_id: plan.tenant_id,
           actor_id: plan.actor_id,
           room_id: plan.room_id,
           participant_id: participant.participant_id,
           role: participant.kind,
           deadline:
             DateTime.add(DateTime.utc_now(), @participant_command_timeout_ms, :millisecond),
           id: Id.generate(:command)
         ) do
      {:ok, command} ->
        {:ok, command}

      {:error, _error} ->
        unsupported(
          ["participants", participant.flow_key],
          "cannot be converted to a runtime participant"
        )
    end
  end

  defp speech_to_text_runtimes(plan, participants, admission, options) do
    Enum.reduce_while(participants, {:ok, %{}}, fn participant, {:ok, runtimes} ->
      case speech_to_text_runtime(plan, participant, admission, options) do
        {:ok, runtime} ->
          {:cont, {:ok, Map.put(runtimes, participant.participant_id, runtime)}}

        {:error, %Error{}} = error ->
          {:halt, error}
      end
    end)
  end

  defp agent_activation_options(
         %ResolvedCallPlan{},
         %ResolvedCallPlan.Participant{kind: :human},
         options
       )
       when is_list(options),
       do: {:ok, nil}

  defp agent_activation_options(
         %ResolvedCallPlan{},
         %ResolvedCallPlan.Participant{
           kind: :agent,
           capabilities: %{model_inference: nil, speech_to_speech: %CapabilitySelection{}}
         },
         options
       )
       when is_list(options),
       do: {:ok, nil}

  defp agent_activation_options(plan, receiver, options) do
    AgentActivationOptions.new(plan, receiver, credential_options(plan, options))
  end

  @doc false
  def connection_speech_to_text(
        %ResolvedCallPlan{} = plan,
        %ResolvedCallPlan.Participant{kind: :human} = participant,
        options
      ) do
    speech_to_text_runtime(plan, participant, :open, options)
  end

  defp speech_to_text_runtime(plan, participant, admission, options) do
    case resolve_provider(
           participant.capabilities.speech_to_text,
           plan.tenant_id,
           credential_options(plan, options),
           :speech_to_text
         ) do
      {:ok, nil} ->
        {:ok, nil}

      {:ok, {provider_module, provider_config} = provider, settings} ->
        with {:ok, native_provider, native_private} <-
               SpeechToTextRuntime.provider(provider, settings),
             {:ok, runtime_provider, provider_private} <-
               SpeechToTextRuntime.conversation(
                 participant.capabilities.speech_to_text,
                 native_provider,
                 native_private
               ),
             media_ingress when is_list(media_ingress) <-
               Keyword.get(settings, :media_ingress),
             {:ok, usage_provider} <-
               usage_provider(
                 plan.tenant_id,
                 participant.capabilities.speech_to_text,
                 SpeechToTextRuntime.usage_identity(provider_module, provider_config)
               ) do
          {:ok,
           %SpeechToTextRuntime{
             call_id: plan.call_id,
             participant_id: participant.participant_id,
             activity_agent_id:
               Vxpipe.CallEngine.SpeechToTextActivitySource.controller_agent_id(
                 plan,
                 participant.participant_id
               ),
             activation_id: participant.activation_id,
             provider: runtime_provider,
             provider_private: provider_private,
             usage_provider: usage_provider,
             media_ingress:
               Keyword.put(
                 media_ingress,
                 :input_admission,
                 admission
               )
           }}
        else
          _invalid_runtime -> unsupported_speech_configuration(participant, :speech_to_text)
        end

      {:error, _reason} ->
        unsupported_speech_configuration(participant, :speech_to_text)
    end
  end

  defp speech_to_speech_runtime(
         %ResolvedCallPlan{},
         %ResolvedCallPlan.Participant{kind: :human},
         _options
       ),
       do: {:ok, nil}

  defp speech_to_speech_runtime(plan, participant, options) do
    case resolve_provider(
           participant.capabilities.speech_to_speech,
           plan.tenant_id,
           credential_options(plan, options),
           :speech_to_speech
         ) do
      {:ok, nil} ->
        {:ok, nil}

      {:ok, {provider_module, _provider_config} = provider, settings} ->
        tool_settings = Keyword.get_lazy(options, :agent_runtime, &InvocationConfig.defaults/0)

        with {:ok, guardrail_options} <-
               Vxpipe.CallEngine.PlanStartup.Guardrails.options(
                 plan,
                 participant,
                 credential_options(plan, options)
               ),
             {:ok, integrations} <- AgentActivationOptions.mcp_integrations(participant, options),
             {:ok, activation, tool_registry} <-
               SpeechToSpeechActivation.resolve(plan, participant, options),
             {:ok, {^provider_module, runtime_options} = runtime_provider, provider_private} <-
               SpeechToSpeechRuntime.provider(provider, settings, activation),
             {:ok, usage_provider} <-
               usage_provider(
                 plan.tenant_id,
                 participant.capabilities.speech_to_speech,
                 SpeechToSpeechRuntime.usage_identity(provider_module, runtime_options)
               ),
             {:ok, output_speech_to_text, output_speech_to_text_private} <-
               output_speech_to_text_runtime(plan, participant, options) do
          {:ok,
           %SpeechToSpeechRuntime{
             call_id: plan.call_id,
             participant_id: participant.participant_id,
             activation_id: participant.activation_id,
             guardrails: Keyword.get(guardrail_options, :guardrails),
             tool_registry: tool_registry,
             tool_invocation_options:
               InvocationConfig.for_participant(plan, participant, tool_settings),
             remote_mcp: SpeechToSpeechActivation.remote_mcp(participant, integrations, options),
             provider: runtime_provider,
             provider_private: provider_private,
             usage_provider: usage_provider,
             output_speech_to_text: output_speech_to_text,
             output_speech_to_text_private: output_speech_to_text_private
           }}
        else
          {:error, %Error{}} = error -> error
          _invalid_runtime -> unsupported_speech_configuration(participant, :speech_to_speech)
        end

      {:error, _reason} ->
        unsupported_speech_configuration(participant, :speech_to_speech)
    end
  end

  defp output_speech_to_text_runtime(
         _plan,
         %ResolvedCallPlan.Participant{capabilities: %{output_speech_to_text: nil}},
         _options
       ),
       do: {:ok, nil, []}

  defp output_speech_to_text_runtime(plan, participant, options) do
    selection = participant.capabilities.output_speech_to_text

    case resolve_provider(
           selection,
           plan.tenant_id,
           credential_options(plan, options),
           :speech_to_text
         ) do
      {:ok, provider, settings} ->
        case SpeechToTextRuntime.provider(provider, settings) do
          {:ok, runtime_provider, private} ->
            {:ok, runtime_provider, private}

          _invalid ->
            unsupported_speech_configuration(participant, :output_speech_to_text)
        end

      {:error, _reason} ->
        unsupported_speech_configuration(participant, :output_speech_to_text)
    end
  end

  def opening_runtime(%ResolvedCallPlan{} = plan, options) do
    opening_text_to_speech_runtime(plan, Map.get(plan.participants, "__entry__"), options)
  end

  defp opening_text_to_speech_runtime(%ResolvedCallPlan{opening_audio: nil}, _entry, _options),
    do: {:ok, nil}

  defp opening_text_to_speech_runtime(
         %ResolvedCallPlan{
           opening_audio: %OpeningAudio{
             type: :text,
             text_to_speech: %CapabilitySelection{} = selection
           }
         } = plan,
         entry,
         options
       ) do
    path = OpeningSource.voice_path(plan.schema_version)
    text_to_speech_runtime(plan, selection, entry, options, path)
  end

  defp opening_text_to_speech_runtime(
         %ResolvedCallPlan{opening_audio: %OpeningAudio{type: :file_url}},
         _entry,
         options
       ) do
    case Keyword.get(options, :opening_audio) do
      %OpeningAudioSettings{} -> {:ok, nil}
      _invalid -> unsupported(["opening_audio"], "file opening audio is not configured")
    end
  end

  defp opening_text_to_speech_runtime(plan, _entry, _options), do: missing_opening_voice(plan)

  @doc false
  def participant_text_to_speech(%ResolvedCallPlan{} = plan, receiver, options) do
    text_to_speech_runtime(plan, receiver, options)
  end

  defp text_to_speech_runtime(plan, receiver, options) do
    text_to_speech_runtime(
      plan,
      receiver.capabilities.text_to_speech,
      receiver,
      options,
      ["participants", receiver.flow_key, "capabilities", "text_to_speech"]
    )
  end

  defp text_to_speech_runtime(plan, selection, participant, options, path) do
    case resolve_provider(
           selection,
           plan.tenant_id,
           credential_options(plan, options),
           :text_to_speech
         ) do
      {:ok, nil} ->
        {:ok, nil}

      {:ok, selected_provider, settings} ->
        with maximum_requests when is_integer(maximum_requests) and maximum_requests > 0 <-
               Keyword.get(settings, :maximum_requests),
             {:ok, {provider_module, provider_options} = provider, provider_private, descriptor} <-
               TextToSpeechRuntime.provider(selected_provider, settings),
             {:ok, usage_provider} <-
               usage_provider(
                 plan.tenant_id,
                 selection,
                 TextToSpeechRuntime.usage_identity(provider_module, provider_options)
               ) do
          {:ok,
           %TextToSpeechRuntime{
             asset_cache_identity:
               %{
                 "descriptor" =>
                   TextToSpeechRuntime.descriptor_cache_identity(selected_provider, descriptor)
               }
               |> Map.put("selection", CapabilitySelection.identity(selection, plan.tenant_id))
               |> put_credential_cache_identity(Keyword.get(settings, :credential_identity)),
             call_id: plan.call_id,
             participant_id: participant.participant_id,
             activation_id: participant.activation_id,
             provider: provider,
             provider_private: provider_private,
             maximum_requests: maximum_requests,
             usage_provider: usage_provider
           }}
        else
          _invalid_runtime ->
            unsupported(path, unsupported_speech_configuration_reason(:text_to_speech))
        end

      {:error, _reason} ->
        unsupported(path, unsupported_speech_configuration_reason(:text_to_speech))
    end
  end

  defp credential_options(plan, options),
    do: Keyword.put(options, :credential_bindings, plan.credential_bindings)

  defp put_credential_cache_identity(identity, nil), do: identity

  defp put_credential_cache_identity(identity, credential),
    do: Map.put(identity, "credential", credential)

  defp current_plan(plan) do
    if Vxpipe.CallEngine.Flow.supported_schema_version?(plan.schema_version) do
      with :ok <- validate_planned_selections(plan), do: validate_response_paths(plan)
    else
      unsupported(["schema_version"], "must use the current inline capability schema")
    end
  end

  defp validate_response_paths(plan) do
    Enum.reduce_while(ResolvedCallPlan.room_participants(plan), :ok, fn
      {_key, %{kind: :agent} = agent}, :ok ->
        case validate_agent_path(agent, plan.decisions) do
          :ok -> {:cont, :ok}
          error -> {:halt, error}
        end

      _other, :ok ->
        {:cont, :ok}
    end)
  end

  defp validate_agent_path(agent, decisions) do
    mode = CapabilityRequirements.planned_model_type(agent)
    kinds = CapabilityRequirements.response_kinds(mode)
    missing = Enum.find(kinds, &is_nil(Map.fetch!(agent.capabilities, &1)))
    inactive = [:model_inference, :text_to_speech, :speech_to_speech] -- kinds
    unexpected = Enum.find(inactive, &Map.fetch!(agent.capabilities, &1))
    event = CapabilityRequirements.unsupported_guardrail_event(agent, mode)

    cond do
      missing ->
        unsupported(
          ["participants", agent.flow_key, "capabilities", Atom.to_string(missing)],
          "is required for this agent's response path"
        )

      unexpected ->
        unsupported(
          ["participants", agent.flow_key, "capabilities", Atom.to_string(unexpected)],
          "is inactive for this agent's response path"
        )

      event ->
        unsupported(
          ["participants", agent.flow_key, "guardrails", Atom.to_string(event)],
          "is not supported for speech-to-speech"
        )

      true ->
        case CapabilityRequirements.decisions_use(agent, decisions) do
          %{selection: nil, path: path} -> unsupported(path, "is required for guardrails")
          _otherwise -> :ok
        end
    end
  end

  defp validate_planned_selections(plan) do
    selections =
      Enum.flat_map(ResolvedCallPlan.room_participants(plan), fn {ref, participant} ->
        for kind <- [
              :speech_to_text,
              :model_inference,
              :text_to_speech,
              :speech_to_speech,
              :output_speech_to_text
            ] do
          {Map.fetch!(participant.capabilities, kind), kind,
           ["participants", ref, "capabilities", Atom.to_string(kind)]}
        end
      end)

    opening =
      case plan.opening_audio do
        %{type: :text, text_to_speech: selection} ->
          [{selection, :text_to_speech, OpeningSource.voice_path(plan.schema_version)}]

        _none ->
          []
      end

    decisions =
      case Map.get(plan, :decisions) do
        nil -> []
        selection -> [{selection, :decisions, ["defaults", "capabilities", "decisions"]}]
      end

    Enum.reduce_while(selections ++ opening ++ decisions, :ok, fn {selection, kind, path}, :ok ->
      case valid_planned_selection(selection, kind, path) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  rescue
    _exception -> unsupported(["capabilities"], "must contain valid inline selections")
  end

  defp valid_planned_selection(nil, _kind, _path), do: :ok

  defp valid_planned_selection(%CapabilitySelection{kind: kind} = selection, kind, path) do
    case CapabilitySelection.validate(selection, path) do
      :ok -> :ok
      {:error, _reason} -> unsupported(path, "must contain a valid inline selection")
    end
  end

  defp valid_planned_selection(_selection, _kind, path),
    do: unsupported(path, "must contain a valid inline selection")

  defp unsupported_speech_configuration(participant, kind) do
    unsupported(
      ["participants", participant.flow_key, "capabilities", Atom.to_string(kind)],
      "must select a supported inline capability with available tenant credentials"
    )
  end

  defp unsupported(path, reason),
    do:
      {:error,
       Error.new(@error_code, @error_message, details: %{"path" => path, "reason" => reason})}
end
