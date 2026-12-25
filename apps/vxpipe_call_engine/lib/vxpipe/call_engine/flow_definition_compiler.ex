defmodule Vxpipe.CallEngine.FlowDefinitionCompiler do
  @moduledoc """
  Resolves a validated flow_definition and invocation through closed registries.
  """

  alias Vxpipe.CallEngine.FlowDefinition
  alias Vxpipe.CallEngine.FlowDefinitionCompiler.Prompts

  alias Vxpipe.CallEngine.Flow.{CapabilitySelection, ToolSelection}

  alias Vxpipe.CallEngine.{
    CallInvocation,
    FlowValidation,
    DurationLimit,
    Id,
    ResolvedCallPlan
  }

  alias Vxpipe.CallEngine.Speech.ConversationLanguages
  alias Vxpipe.CallEngine.RemoteMCP.IntegrationCatalog
  alias Vxpipe.CallEngine.Tool.PlatformCatalog
  alias Vxpipe.CallEngine.Tool.ParticipantTransfer.Binding, as: TransferBinding

  alias Vxpipe.CallEngine.ResolvedCallPlan.{
    CallVariables,
    ToolBinding,
    ToolVisibility,
    VariableSection
  }

  alias Vxpipe.CallEngine.ResolvedCallPlan.MediaPolicy, as: ResolvedMediaPolicy

  @code :flow_resolution_failed
  @message "The flow could not be resolved."

  @spec compile(FlowDefinition.t(), CallInvocation.t(), map(), keyword()) ::
          {:ok, ResolvedCallPlan.t()} | {:error, Vxpipe.CallEngine.Error.t()}
  def compile(
        %FlowDefinition{} = flow_definition,
        %CallInvocation{} = invocation,
        registries,
        options \\ []
      )
      when is_map(registries) and is_list(options) do
    with :ok <- matching_flow(flow_definition, invocation),
         :ok <- validate_model_uses(flow_definition, options),
         {:ok, host_tools} <- registry(registries, :host_tools),
         {:ok, call_variables} <-
           resolve_call_variables(flow_definition.call_variables, invocation.initial_variables),
         {:ok, base_participants} <-
           resolve_participants(
             flow_definition,
             host_tools,
             Map.get(registries, :mcp_integrations),
             invocation.tenant_id
           ),
         {:ok, media_policy} <-
           resolve_media_policy(
             flow_definition.media_policy,
             participant_ids(base_participants),
             ["media_policy"]
           ),
         {:ok, participants} <-
           resolve_transfer_bindings(base_participants, flow_definition.revision),
         {:ok, prompted} <-
           Prompts.resolve(
             participants,
             flow_definition,
             Keyword.get(options, :prompt_sources, %{})
           ),
         {:ok, tool_visibility} <-
           resolve_tool_visibility(
             Keyword.get(options, :tool_visibility, flow_definition.tool_visibility),
             prompted
           ),
         {:ok, max_duration_ms} <- DurationLimit.resolve(flow_definition.max_duration_ms, options),
         {:ok, conversation_languages} <- resolve_conversation_languages(flow_definition),
         {:ok, decisions} <- resolve_decisions(flow_definition) do
      plan = %ResolvedCallPlan{
        flow_id: flow_definition.resource_id,
        flow_revision: flow_definition.revision,
        schema_version: flow_definition.schema_version,
        tenant_id: invocation.tenant_id,
        tenant_timezone: invocation.tenant_timezone,
        actor_id: invocation.actor_id,
        call_id: invocation.call_id,
        room_id: invocation.room_id,
        transport: invocation.transport,
        entry_caller: flow_definition.entry_caller,
        entry_receiver: flow_definition.entry_receiver,
        direction: flow_definition.direction,
        phone_handler: flow_definition.phone_handler,
        ring_timeout_ms: flow_definition.ring_timeout_ms,
        dtmf_source: flow_definition.dtmf_source,
        wait_sounds: flow_definition.wait_sounds,
        media_policy: media_policy,
        participants: prompted,
        transfer_policy: flow_definition.transfer_policy,
        call_variables: call_variables,
        tool_visibility: tool_visibility,
        max_duration_ms: max_duration_ms,
        decisions: decisions
      }

      {:ok, ConversationLanguages.pin(plan, conversation_languages)}
    end
  end

  defp plan_participants(flow_definition) do
    Map.put_new_lazy(flow_definition.participants, "__entry__", fn ->
      {:ok, entry} =
        Vxpipe.CallEngine.Flow.Participant.new("__entry__", %{type: "entry"},
          entry_receiver: flow_definition.entry_receiver,
          entry_backup: Vxpipe.CallEngine.Flow.PhoneHandler.backup(flow_definition.phone_handler)
        )

      entry
    end)
  end

  defp resolve_conversation_languages(flow_definition) do
    case Map.get(flow_definition, :conversation_languages) do
      nil ->
        {:ok, nil}

      values ->
        case ConversationLanguages.validate(values) do
          {:ok, tags} ->
            {:ok, tags}

          :error ->
            invalid(["conversation_languages"], "must list distinct supported language tags")
        end
    end
  end

  defp resolve_decisions(flow_definition) do
    case Enum.find(
           Vxpipe.CallEngine.Flow.CapabilityRequirements.consumers(flow_definition),
           &(&1.kind == :decisions)
         ) do
      %{selection: %CapabilitySelection{} = selection, path: path} ->
        with :ok <- CapabilitySelection.validate(selection, path), do: {:ok, selection}

      _unused_or_missing ->
        {:ok, nil}
    end
  end

  defp resolve_tool_visibility(
         %Vxpipe.CallEngine.Flow.ToolVisibility{} = policy,
         participants
       ) do
    overrides =
      Map.new(policy.overrides, fn {flow_key, tool_levels} ->
        participant = Map.fetch!(participants, flow_key)
        {participant.participant_id, tool_levels}
      end)

    {:ok, %ToolVisibility{default: policy.default, overrides: overrides}}
  end

  defp resolve_tool_visibility(_invalid, _participants) do
    invalid(["tool_visibility"], "is not a validated trusted policy")
  end

  defp matching_flow(flow_definition, invocation) do
    cond do
      flow_definition.resource_id != invocation.flow_id ->
        invalid(["flow", "id"], "does not match the selected flow")

      flow_definition.revision != invocation.flow_revision ->
        invalid(["flow", "revision"], "does not match the selected flow")

      true ->
        :ok
    end
  end

  defp registry(registries, key) do
    case Map.fetch(registries, key) do
      {:ok, value} when is_map(value) -> {:ok, value}
      _error -> invalid(["registries", Atom.to_string(key)], "is unavailable")
    end
  end

  defp resolve_participants(
         flow_definition,
         host_tools,
         mcp_integrations,
         tenant_id
       ) do
    participants = plan_participants(flow_definition)

    identities =
      Map.new(participants, fn {key, participant} ->
        activation_id = if participant.kind == :agent, do: Id.generate(:activation), else: nil

        {key, %{participant_id: Id.generate(:participant), activation_id: activation_id}}
      end)

    participant_ids =
      Map.new(identities, fn {key, identity} -> {key, identity.participant_id} end)

    Enum.reduce_while(participants, {:ok, %{}}, fn {key, participant}, {:ok, acc} ->
      case resolve_participant(
             participant,
             flow_definition,
             host_tools,
             mcp_integrations,
             tenant_id,
             Map.fetch!(identities, key),
             participant_ids
           ) do
        {:ok, resolved} -> {:cont, {:ok, Map.put(acc, key, resolved)}}
        {:error, _error} = error -> {:halt, error}
      end
    end)
  end

  defp resolve_participant(
         %Vxpipe.CallEngine.Flow.Participant{} = participant,
         flow_definition,
         host_tools,
         mcp_integrations,
         tenant_id,
         identity,
         participant_ids
       ) do
    runtimes =
      Vxpipe.CallEngine.Flow.CapabilityRequirements.runtimes(participant, flow_definition)

    with {:ok, capabilities} <- resolve_capabilities(runtimes, participant),
         {:ok, tools} <- resolve_tools(participant, host_tools, mcp_integrations, tenant_id),
         {:ok, while_present} <-
           resolve_media_policy(
             participant.while_present,
             participant_ids,
             ["participants", participant.flow_key, "while_present"]
           ) do
      opening = build_opening(participant)
      opening_voice_path = opening_voice_path(runtimes)

      {:ok,
       %ResolvedCallPlan.Participant{
         flow_key: participant.flow_key,
         participant_id: identity.participant_id,
         activation_id: identity.activation_id,
         kind: participant.kind,
         name: participant.name,
         model_type:
           if(participant.kind == :agent,
             do:
               Vxpipe.CallEngine.Flow.CapabilityRequirements.model_type(
                 participant,
                 flow_definition
               )
           ),
         description: participant.description,
         connection: participant.connection,
         transfer_notice: participant.transfer_notice,
         prompt: nil,
         first_message: participant.first_message,
         first_message_text: participant.first_message_text,
         capabilities: capabilities,
         opening: opening,
         opening_voice_path: opening_voice_path,
         while_present: while_present,
         tools: tools,
         briefing_template: participant.briefing_template,
         keypad_actions: participant.keypad_actions,
         wait_for_key_ms: participant.wait_for_key_ms,
         on_no_key: participant.on_no_key,
         transfers: participant.transfers,
         transfer_history:
           if(participant.kind == :agent,
             do: %Vxpipe.CallEngine.Flow.TransferHistory{mode: :fresh, turns: nil}
           ),
         variable_permissions: participant.variable_permissions,
         guardrails: participant.guardrails,
         outbound_from: outbound_from(flow_definition, participant)
       }}
    end
  end

  defp build_opening(%{kind: :entry, opening: nil}), do: nil

  defp build_opening(%{kind: :entry, opening: %{type: :text, text: text}}) do
    %ResolvedCallPlan.OpeningAudio{type: :text, text: text, url: nil}
  end

  defp build_opening(%{kind: :entry, opening: %{type: :file_url, url: url}}) do
    %ResolvedCallPlan.OpeningAudio{type: :file_url, text: nil, url: url}
  end

  defp build_opening(_participant), do: nil

  defp opening_voice_path(runtimes) when is_list(runtimes) do
    case Enum.find(runtimes, &(&1.kind == :text_to_speech and &1.purpose == :opening)) do
      %{path: path} -> path
      nil -> nil
    end
  end

  defp outbound_from(_flow, %{
         connection: %{
           mode: :dial,
           admission: :transfer,
           caller_id: %{type: :number, number: number}
         }
       }),
       do: number

  defp outbound_from(%{direction: :incoming} = flow_definition, %{
         connection: %{
           mode: :dial,
           admission: :transfer,
           service: service,
           caller_id: %{type: :incoming_number}
         }
       }) do
    case Map.fetch!(flow_definition.participants, flow_definition.entry_caller).connection do
      %{mode: :receive, admission: :start_call, service: ^service, number: number} -> number
      _ -> nil
    end
  end

  defp outbound_from(_flow, _participant), do: nil

  defp participant_ids(participants) do
    Map.new(participants, fn {flow_key, participant} ->
      {flow_key, participant.participant_id}
    end)
  end

  defp resolve_media_policy(policy, participant_ids, path) do
    case ResolvedMediaPolicy.resolve(policy, participant_ids) do
      {:ok, resolved} -> {:ok, resolved}
      :error -> invalid(path, "is not a validated trusted media policy")
    end
  end

  defp resolve_call_variables(call_variables, initial_variables) do
    with :ok <- validate_initial_variables(call_variables.sections, initial_variables) do
      sections =
        Map.new(call_variables.sections, fn {name, section} ->
          {name,
           %VariableSection{
             name: name,
             schema: section.schema,
             validator: section.validator,
             value: Map.get(initial_variables, name),
             revision: 0
           }}
        end)

      {:ok, %CallVariables{sections: sections}}
    end
  end

  defp resolve_transfer_bindings(participants, revision) do
    participants
    |> Enum.sort_by(fn {flow_key, _participant} -> flow_key end)
    |> Enum.reduce_while({:ok, participants}, fn {flow_key, participant}, {:ok, acc} ->
      case transfer_binding(participant, participants, revision) do
        {:ok, nil} ->
          {:cont, {:ok, acc}}

        {:ok, binding} ->
          if Map.has_key?(participant.tools, "transfer") do
            {:halt,
             invalid(
               ["participants", flow_key, "tools", "transfer"],
               "collides with the generated transfer tool"
             )}
          else
            transfer_tool = %ToolBinding{
              name: "transfer",
              type: :participant_transfer,
              conversation_mode: :blocking,
              action: nil,
              remote: nil,
              transfer: binding
            }

            updated = %{
              participant
              | tools: Map.put(participant.tools, "transfer", transfer_tool)
            }

            {:cont, {:ok, Map.put(acc, flow_key, updated)}}
          end
      end
    end)
  end

  defp transfer_binding(%ResolvedCallPlan.Participant{kind: :entry}, _participants, _revision),
    do: {:ok, nil}

  defp transfer_binding(%ResolvedCallPlan.Participant{transfers: []}, _participants, _revision),
    do: {:ok, nil}

  defp transfer_binding(%ResolvedCallPlan.Participant{} = source, participants, revision) do
    targets =
      Map.new(source.transfers, fn flow_key ->
        destination = Map.fetch!(participants, flow_key)

        target = %{
          flow_key: flow_key,
          participant_id: destination.participant_id,
          description: destination.description,
          reason_required: destination.kind == :human
        }

        {flow_key,
         if(destination.name, do: Map.put(target, :name, destination.name), else: target)}
      end)

    {:ok,
     %TransferBinding{
       source_flow_key: source.flow_key,
       source_participant_id: source.participant_id,
       source_activation_id: source.activation_id,
       targets: targets,
       guardrails_policy_revision: revision,
       guardrails_policy_digest:
         Vxpipe.CallEngine.Guardrails.TransferAdmission.policy_digest(transfer_questions(source))
     }}
  end

  defp transfer_questions(%{guardrails: %{before_outgoing_transfer: questions}})
       when is_list(questions),
       do: questions

  defp transfer_questions(_source), do: []

  defp validate_initial_variables(sections, initial_variables) do
    Enum.reduce_while(initial_variables, :ok, fn
      {name, value}, :ok when is_binary(name) ->
        case Map.fetch(sections, name) do
          {:ok, section} ->
            case JSV.validate(value, section.validator, cast: false) do
              {:ok, ^value} -> {:cont, :ok}
              {:error, _error} -> {:halt, invalid(["variables", name], "is invalid")}
            end

          :error ->
            {:halt, invalid(["variables", name], "is not a declared section")}
        end

      {_name, _value}, :ok ->
        {:halt, invalid(["variables", "<invalid-key>"], "section names must be strings")}
    end)
  end

  defp resolve_capabilities(_runtimes, %{kind: :human, capabilities: caps} = participant)
       when not is_nil(caps.speech_to_speech) do
    invalid(
      ["participants", participant.flow_key, "capabilities"],
      "speech-to-speech selections are only supported for agent participants"
    )
  end

  defp resolve_capabilities(runtimes, participant) when is_list(runtimes) do
    Enum.reduce_while(runtimes, {:ok, %ResolvedCallPlan.Capabilities{}}, fn use, {:ok, acc} ->
      case resolve_capability(use.selection, use.kind, use.path, participant.kind) do
        {:ok, selection} -> {:cont, {:ok, put_capability(acc, use.kind, selection)}}
        {:error, _error} = error -> {:halt, error}
      end
    end)
  end

  defp resolve_capability(nil, :model_inference, _path, :agent), do: {:ok, nil}

  defp resolve_capability(nil, _kind, _path, _participant_kind), do: {:ok, nil}

  defp resolve_capability(
         %CapabilitySelection{kind: kind} = selection,
         kind,
         path,
         _participant_kind
       ) do
    with :ok <- CapabilitySelection.validate(selection, path) do
      {:ok, selection}
    end
  end

  defp resolve_capability(_selection, _kind, path, _participant_kind),
    do: invalid(path, "must be a validated inline capability selection")

  defp put_capability(capabilities, :speech_to_text, selection),
    do: %{capabilities | speech_to_text: selection}

  defp put_capability(capabilities, :model_inference, selection),
    do: %{capabilities | model_inference: selection}

  defp put_capability(capabilities, :text_to_speech, selection),
    do: %{capabilities | text_to_speech: selection}

  defp put_capability(capabilities, :speech_to_speech, selection),
    do: %{capabilities | speech_to_speech: selection}

  defp validate_model_uses(flow_definition, options) do
    if Keyword.get(options, :draft_validation, false) do
      :ok
    else
      case FlowDefinition.model_issues(flow_definition) do
        [] -> :ok
        [error | _] -> {:error, error}
      end
    end
  end

  defp resolve_tools(
         %Vxpipe.CallEngine.Flow.Participant{kind: :human},
         _host_tools,
         _mcp_integrations,
         _tenant_id
       ),
       do: {:ok, %{}}

  defp resolve_tools(
         %Vxpipe.CallEngine.Flow.Participant{} = participant,
         host_tools,
         mcp_integrations,
         tenant_id
       ) do
    Enum.reduce_while(participant.tools, {:ok, %{}}, fn {name, selection}, {:ok, acc} ->
      path = ["participants", participant.flow_key, "tools", name]

      case resolve_tool(selection, host_tools, mcp_integrations, tenant_id, path) do
        {:ok, binding} -> {:cont, {:ok, Map.put(acc, name, binding)}}
        {:error, _error} = error -> {:halt, error}
      end
    end)
  end

  defp resolve_tool(
         %ToolSelection{
           name: name,
           type: :host,
           tool: tool,
           conversation_mode: conversation_mode
         },
         host_tools,
         _mcp_integrations,
         _tenant_id,
         path
       ) do
    cond do
      name != tool ->
        invalid(path, "must use the static Action name as its local key in this schema subset")

      true ->
        case Map.fetch(host_tools, tool) do
          {:ok, action} when is_atom(action) ->
            validate_action(name, action, conversation_mode, path)

          _error ->
            invalid(path, "does not resolve to an available host tool")
        end
    end
  end

  defp resolve_tool(
         %ToolSelection{
           name: name,
           type: :platform,
           tool: tool,
           conversation_mode: conversation_mode
         },
         _host_tools,
         _mcp_integrations,
         _tenant_id,
         path
       ) do
    case PlatformCatalog.fetch(tool) do
      {:ok, action} -> validate_platform_action(name, tool, action, conversation_mode, path)
      :error -> invalid(path, "does not resolve to an available platform tool")
    end
  end

  defp resolve_tool(
         %ToolSelection{
           name: name,
           type: :mcp,
           integration: integration,
           tool: tool,
           conversation_mode: conversation_mode
         },
         _host_tools,
         %IntegrationCatalog{} = integrations,
         tenant_id,
         path
       ) do
    case IntegrationCatalog.resolve(integrations, tenant_id, integration, tool) do
      {:ok, remote} ->
        {:ok,
         %ToolBinding{
           name: name,
           type: :mcp,
           conversation_mode: conversation_mode,
           action: nil,
           remote: remote
         }}

      {:error, _reason} ->
        invalid(path, "does not resolve to an available remote MCP tool")
    end
  end

  defp resolve_tool(
         %ToolSelection{type: :mcp},
         _host_tools,
         _mcp_integrations,
         _tenant_id,
         path
       ) do
    invalid(path, "does not resolve to an available remote MCP tool")
  end

  defp validate_action(name, action, conversation_mode, path) do
    if Code.ensure_loaded?(action) and function_exported?(action, :definition, 0) and
         function_exported?(action, :execute, 2) do
      tool_definition = action.definition()

      if tool_definition.name == name do
        {:ok,
         %ToolBinding{
           name: name,
           type: :host,
           conversation_mode: conversation_mode,
           action: action,
           remote: nil
         }}
      else
        invalid(path, "does not match the registered host tool name")
      end
    else
      invalid(path, "does not implement the host tool contract")
    end
  end

  defp validate_platform_action(name, tool, action, conversation_mode, path) do
    if Code.ensure_loaded?(action) and function_exported?(action, :definition, 0) and
         function_exported?(action, :execute, 2) do
      tool_definition = action.definition()

      if tool_definition.name == tool do
        {:ok,
         %ToolBinding{
           name: name,
           type: :platform,
           conversation_mode: conversation_mode,
           action: action,
           remote: nil
         }}
      else
        invalid(path, "does not match the platform tool name")
      end
    else
      invalid(path, "does not implement the platform tool contract")
    end
  end

  defp invalid(path, reason), do: FlowValidation.invalid(@code, @message, path, reason)
end
