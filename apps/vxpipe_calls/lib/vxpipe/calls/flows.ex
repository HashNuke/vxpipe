defmodule Vxpipe.Calls.Flows do
  @moduledoc """
  Trusted host flow revision and participant-route workflows.

  External authors must enter through `Vxpipe.Calls.FlowAuthoring`, which
  establishes the writing principal's service permissions before delegating here.
  A tenant key argument by itself is a resource locator, not authentication.
  """

  alias Vxpipe.CallEngine.{FlowDefinition, CallInvocation, Error}

  alias Vxpipe.Calls.{
    CallPlanCompiler,
    FlowCallerIds,
    FlowCredentials,
    FlowGuardrailIds,
    FlowKeySequence,
    FlowRevision,
    FlowVoiceRequirements,
    FlowVoiceSummaries,
    ParticipantRoute,
    PrivateMaterial,
    PublicId,
    Repositories,
    TelephonyRoute
  }

  @maximum_attempts 4

  # Browser editors advertise typed prompt-mention support with this version.
  # Older browsers send no signal and must fail closed over typed bindings.
  @prompt_mentions_version 1

  @spec save(String.t(), map(), keyword()) :: {:ok, FlowRevision.t()} | {:error, term()}
  def save(tenant_key, flow_definition, options \\ [])

  def save(tenant_key, flow_definition, options) when is_map(flow_definition) do
    with {:ok, flow_repository, flow_definition} <- draft_inputs(tenant_key, flow_definition, options),
         {:ok, flow_id} <- flow_id(flow_repository, options) do
      save_loop(flow_repository, tenant_key, flow_id, flow_definition, options, @maximum_attempts)
    end
  end

  def save(_tenant_key, _source, _options), do: {:error, :invalid_flow_source}

  def validate(tenant_key, flow_definition, options) when is_map(flow_definition) do
    with {:ok, repository, flow_definition} <- draft_inputs(tenant_key, flow_definition, options),
         {:ok, id, next} <- validation_target(repository, tenant_key, options),
         {:ok, prepared, prior, _assigned} <-
           prepare_source(repository, tenant_key, id, next, flow_definition, options, nil),
         {:ok, checked} <- check_draft(tenant_key, id, next, prepared, prior, options) do
      flow_definition = checked.flow_definition

      {:ok,
       %{
         validation_errors: checked.errors,
         publication_blockers: checked.errors ++ publication_issues(flow_definition, tenant_key, options),
         validation_warnings: checked.warnings,
         effective: %{
           direction: flow_definition.direction,
           record_audio: flow_definition.media_policy.record_audio,
           save_transcripts: flow_definition.media_policy.save_transcripts,
           max_duration_ms: checked.max_duration_ms,
           attempt_timeout_ms: flow_definition.transfer_policy.attempt_timeout_ms
         }
       }}
    end
  end

  defp publication_issues(flow_definition, tenant_key, options) do
    case Vxpipe.Calls.DataRequestPolicy.publication(flow_definition, tenant_key, options) do
      {:ok, _bindings} -> []
      {:error, %Error{} = error} -> [Error.to_public(error)]
    end
  end

  # A new candidate has no history. Supply only a compiler-local identity.
  defp validation_target(repository, tenant_key, options) do
    case Keyword.fetch(options, :flow_id) do
      :error ->
        {:ok, "1", 1}

      {:ok, id} ->
        with {:ok, next} <- Repositories.call(repository, :next_revision, [tenant_key, id]),
             do: {:ok, id, next}
    end
  end

  defp draft_inputs(tenant_key, flow_definition, options) do
    with :ok <- public_source(flow_definition),
         {:ok, credential_repository} <- Repositories.fetch(options, :credential_repository),
         {:ok, _tenant} <-
           Repositories.call(credential_repository, :fetch_tenant, [tenant_key]),
         {:ok, flow_repository} <-
           Repositories.fetch(options, :flow_repository),
         {:ok, flow_definition} <- json_safe(flow_definition),
         :ok <- validate_voice_requirements(flow_definition, options) do
      {:ok, flow_repository, flow_definition}
    else
      {:error, :not_found} -> {:error, :tenant_not_found}
      {:error, _reason} = error -> error
    end
  end

  @spec fetch(String.t(), String.t(), pos_integer(), keyword()) ::
          {:ok, FlowRevision.t()} | {:error, term()}
  def fetch(tenant_key, flow_id, revision, options \\ []) do
    with {:ok, repository} <- Repositories.fetch(options, :flow_repository),
         {:ok, stored} <-
           Repositories.call(repository, :fetch_revision, [tenant_key, flow_id, revision]) do
      {:ok, with_current_warnings(stored, options)}
    end
  end

  @spec publish(String.t(), String.t(), pos_integer(), keyword()) ::
          {:ok, FlowRevision.t()} | {:error, term()}
  def publish(tenant_key, flow_id, revision, options \\ []) do
    with {:ok, repository} <- Repositories.fetch(options, :flow_repository),
         {:ok, stored} <-
           Repositories.call(repository, :fetch_revision, [tenant_key, flow_id, revision]),
         {:ok, flow_definition} <- FlowDefinition.new(stored.flow_definition, resource_id: flow_id, revision: revision),
         {:ok, current, references} <- FlowCallerIds.check(flow_definition, tenant_key, options) do
      errors =
        Enum.reject(stored.validation_errors, &FlowCallerIds.stored_issue?/1) ++
          Enum.map(current, &Error.to_public/1)

      if errors != [] and errors == stored.validation_errors and references == %{} do
        {:error, {:flow_not_publishable, errors}}
      else
        publish_checked(repository, flow_definition, stored, errors, references, options)
      end
    end
  end

  defp publish_checked(repository, flow_definition, stored, errors, references, options) do
    lock_options =
      Keyword.merge(options,
        outbound_number_required?: errors == [],
        telephony_publication?: errors == [],
        caller_id_service_references: references
      )

    with :ok <- validate_voice_requirements(stored.flow_definition, options),
         {:ok, _requests} <-
           Vxpipe.Calls.DataRequestPolicy.publication(flow_definition, stored.tenant_key, options),
         {:ok, result} <-
           FlowCredentials.with_active(flow_definition, stored.tenant_key, lock_options, fn ->
             identity = [stored.tenant_key, stored.flow_id, stored.revision]

             with :ok <- refresh_errors(repository, identity, references, errors) do
               if errors == [],
                 do: Repositories.call(repository, :publish_revision, identity ++ [now(options)]),
                 else: {:ok, {:blocked, errors}}
             end
           end) do
      case result do
        {:blocked, errors} -> {:error, {:flow_not_publishable, errors}}
        published -> {:ok, %{published | validation_warnings: recording_warnings(flow_definition, options)}}
      end
    end
  end

  defp refresh_errors(_repository, _identity, refs, _errors) when map_size(refs) == 0, do: :ok

  defp refresh_errors(repository, identity, _refs, errors),
    do: Repositories.call(repository, :update_validation_errors, identity ++ [errors])

  @spec resolve_route(String.t(), String.t(), keyword()) ::
          {:ok, ParticipantRoute.t()} | {:error, term()}
  def resolve_route(tenant_key, route_key, options \\ []) do
    with {:ok, repository} <- Repositories.fetch(options, :flow_repository) do
      Repositories.call(repository, :resolve_route, [tenant_key, route_key])
    end
  end

  @spec resolve_telephony_route(
          {:tenant, String.t()},
          String.t(),
          String.t(),
          keyword()
        ) :: {:ok, TelephonyRoute.t()} | {:error, term()}
  def resolve_telephony_route(scope, service, number, options \\ []) do
    with :ok <- telephony_scope(scope),
         true <- is_binary(service) and byte_size(service) > 0,
         true <- is_binary(number) and byte_size(number) > 0,
         {:ok, repository} <- Repositories.fetch(options, :flow_repository) do
      Repositories.call(repository, :resolve_telephony_route, [scope, service, number])
    else
      false -> {:error, :invalid_telephony_route}
      {:error, _reason} = error -> error
    end
  end

  defp flow_id(repository, options) do
    case Keyword.fetch(options, :flow_id) do
      {:ok, id} -> {:ok, id}
      :error -> Repositories.call(repository, :allocate_id, [])
    end
  end

  defp guardrail_source(flow_definition, predecessor, options, nil) do
    if FlowGuardrailIds.supported?(flow_definition) and FlowGuardrailIds.has_guardrail_questions?(flow_definition) do
      generator = Keyword.get(options, :guardrail_id_generator, &FlowGuardrailIds.default_id/0)
      known = FlowGuardrailIds.known_ids(predecessor)

      result =
        if predecessor,
          do: FlowGuardrailIds.assign_update(flow_definition, known, generator),
          else: FlowGuardrailIds.assign_new(flow_definition, generator)

      with {:ok, assigned} <- result do
        {:ok, assigned, {assigned["participants"], known}}
      end
    else
      {:ok, flow_definition, nil}
    end
  end

  defp guardrail_source(flow_definition, predecessor, _options, {participants, known} = original) do
    assigned = Map.put(flow_definition, "participants", participants)

    with :ok <-
           FlowGuardrailIds.verify_persisted(
             assigned,
             FlowGuardrailIds.known_ids(predecessor),
             known
           ) do
      {:ok, assigned, original}
    end
  end

  defp save_loop(
         repository,
         tenant_key,
         flow_id,
         client_source,
         options,
         attempts_left,
         guardrails \\ nil
       ) do
    with {:ok, next} <- Repositories.call(repository, :next_revision, [tenant_key, flow_id]),
         :ok <- check_save_head(next, options),
         {:ok, flow_definition, prior, assigned} <-
           prepare_source(
             repository,
             tenant_key,
             flow_id,
             next,
             client_source,
             options,
             guardrails
           ) do
      case insert_draft(
             repository,
             tenant_key,
             flow_id,
             next,
             flow_definition,
             prior,
             options
           ) do
        {:error, :revision_conflict} = conflict ->
          cond do
            Keyword.has_key?(options, :base_revision) ->
              conflict

            attempts_left == 1 ->
              {:error, :revision_generation_exhausted}

            true ->
              save_loop(
                repository,
                tenant_key,
                flow_id,
                client_source,
                options,
                attempts_left - 1,
                assigned
              )
          end

        result ->
          result
      end
    end
  end

  # Base freshness is validated centrally in FlowKeySequence.prepare/3, which
  # rejects any explicit base on creation and requires a strict positive
  # integer equal to the predecessor on update. This guard only catches an
  # allocated creation colliding with existing revisions.
  defp check_save_head(next, options) do
    if next > 1 and not Keyword.has_key?(options, :flow_id) do
      {:error, :revision_conflict}
    else
      :ok
    end
  end

  # Stale-browser authoring protection for typed prompt mentions. A browser
  # editor that does not advertise typed-mention support must not save over a
  # revision that already carries qualified participant/tool bindings: the old
  # editor cannot render that metadata and would silently discard it. Modern
  # browsers send :prompt_mentions_version; raw external authors (bearer keys,
  # MCP) own their bytes and need no signal. This runs on every save-loop
  # attempt so a concurrent typed-mention introduction fails closed with a
  # refresh-required conflict instead of rebasing through the retry loop.
  defp check_browser_mentions_support(predecessor_source, options) do
    cond do
      Keyword.get(options, :browser_authoring) !== true -> :ok
      Keyword.get(options, :prompt_mentions_version) === @prompt_mentions_version -> :ok
      typed_prompt_mentions?(predecessor_source) -> {:error, :revision_conflict}
      true -> :ok
    end
  end

  # The guard scans raw stored bytes so historic revisions keep their exact
  # checks; only the new typed markers trigger it. Legacy participant and
  # variable occurrences never do.
  defp typed_prompt_mentions?(%{} = flow_definition) do
    case mention_participants(flow_definition) do
      participants when is_map(participants) ->
        Enum.any?(participants, fn {_ref, participant} -> typed_participant?(participant) end)

      _other ->
        false
    end
  end

  defp typed_prompt_mentions?(_source), do: false

  defp mention_participants(flow_definition) do
    Map.get(flow_definition, "participants", Map.get(flow_definition, :participants))
  end

  defp typed_participant?(%{} = participant) do
    mentions = Map.get(participant, "prompt_mentions", Map.get(participant, :prompt_mentions))

    is_list(mentions) and Enum.any?(mentions, &typed_mention?/1)
  end

  defp typed_participant?(_participant), do: false

  defp typed_mention?(%{} = mention) do
    syntax = Map.get(mention, "syntax", Map.get(mention, :syntax))
    kind = Map.get(mention, "kind", Map.get(mention, :kind))

    syntax in ["qualified", :qualified] or kind in ["tool", :tool]
  end

  defp typed_mention?(_mention), do: false

  defp prepare_source(repository, tenant_key, flow_id, next, client_source, options, guardrails) do
    with {:ok, inputs} <-
           fetch_prior_sources(repository, tenant_key, flow_id, next, client_source),
         :ok <- check_browser_mentions_support(inputs.predecessor_source, options),
         {:ok, effective_source} <-
           FlowKeySequence.prepare(client_source, options, inputs),
         {:ok, flow_definition, assigned} <-
           guardrail_source(effective_source, inputs.predecessor_source, options, guardrails) do
      {:ok, flow_definition, inputs.predecessor_source, assigned}
    end
  end

  defp check_draft(tenant_key, flow_id, revision_number, flow_definition, predecessor, options) do
    with {:ok, flow_definition} <-
           FlowDefinition.new(flow_definition, resource_id: flow_id, revision: revision_number),
         :ok <- preserve_direction(predecessor, flow_definition),
         :ok <- FlowCredentials.check(flow_definition, tenant_key, options),
         {:ok, caller_id_issues, references} <- FlowCallerIds.check(flow_definition, tenant_key, options),
         {:ok, protocol} <- Vxpipe.CallEngine.AgentProtocol.capture(),
         {:ok, validation_errors, validation_warnings, duration} <-
           validate_draft(
             flow_definition,
             tenant_key,
             Keyword.put(options, :agent_protocol, protocol)
           ) do
      {:ok,
       %{
         flow_definition: flow_definition,
         protocol: protocol,
         references: references,
         errors: validation_errors ++ Enum.map(caller_id_issues, &Error.to_public/1),
         warnings: validation_warnings,
         max_duration_ms: duration
       }}
    end
  end

  defp insert_draft(
         repository,
         tenant_key,
         flow_id,
         revision_number,
         raw_flow_definition,
         predecessor,
         options
       ) do
    with {:ok, checked} <-
           check_draft(tenant_key, flow_id, revision_number, raw_flow_definition, predecessor, options) do
      flow_definition = checked.flow_definition
      routes = participant_routes(flow_definition, tenant_key, options)
      telephony_routes = telephony_routes(flow_definition, tenant_key)

      revision = %FlowRevision{
        tenant_key: tenant_key,
        flow_id: flow_id,
        revision: revision_number,
        schema_version: flow_definition.schema_version,
        flow_definition: raw_flow_definition,
        source_digest: source_digest(raw_flow_definition),
        compiled_metadata: Map.put(compiled_metadata(flow_definition), "agent_protocol", checked.protocol),
        validation_errors: checked.errors,
        validation_warnings: checked.warnings,
        routes: routes,
        telephony_routes: telephony_routes,
        published_at: nil,
        inserted_at: now(options)
      }

      renames =
        FlowVoiceSummaries.normalize_renames(Keyword.get(options, :participant_renames))

      options = Keyword.put(options, :caller_id_service_references, checked.references)

      FlowCredentials.with_active(flow_definition, tenant_key, options, fn ->
        Repositories.call(repository, :insert_revision, [tenant_key, revision, routes, renames])
      end)
    end
  end

  defp fetch_prior_sources(_repository, _tenant_key, _flow_id, 1, _source),
    do: {:ok, %{predecessor_revision: nil, predecessor_source: nil, history_high: 0}}

  defp fetch_prior_sources(repository, tenant_key, flow_id, next, flow_definition) do
    predecessor = next - 1

    with {:ok, stored} <-
           Repositories.call(repository, :fetch_revision, [tenant_key, flow_id, predecessor]) do
      prior = stored.flow_definition
      occupied = FlowKeySequence.occupied(prior)
      floor = FlowKeySequence.watermark(prior)

      needs_history =
        is_nil(floor) and
          (Map.has_key?(flow_definition, "participant_key_sequence") or
             not MapSet.subset?(FlowKeySequence.occupied(flow_definition), occupied))

      prior_floor =
        if needs_history and predecessor > 1,
          do: sequence_floor(repository, tenant_key, flow_id, predecessor),
          else: {:ok, floor || 0}

      with {:ok, high} <- prior_floor do
        {:ok,
         %{
           predecessor_revision: predecessor,
           predecessor_source: prior,
           history_high: max(high, Enum.max(occupied, fn -> 0 end))
         }}
      end
    end
  end

  defp sequence_floor(repository, tenant_key, flow_id, predecessor) do
    {module, _context} = repository

    if function_exported?(module, :participant_key_floor, 4) do
      Repositories.call(repository, :participant_key_floor, [tenant_key, flow_id, predecessor])
    else
      fallback_history_high(repository, tenant_key, flow_id, predecessor)
    end
  end

  defp fallback_history_high(repository, tenant_key, flow_id, predecessor) do
    Enum.reduce_while(1..predecessor, {:ok, 0}, fn revision_number, {:ok, acc} ->
      case Repositories.call(repository, :fetch_revision, [tenant_key, flow_id, revision_number]) do
        {:ok, stored} ->
          {:cont, {:ok, max(acc, FlowKeySequence.floor(stored.flow_definition))}}

        {:error, _reason} = error ->
          {:halt, error}
      end
    end)
  end

  defp validate_voice_requirements(flow_definition, options) do
    if Keyword.get(options, :require_explicit_tts_voice, false),
      do: FlowVoiceRequirements.validate(flow_definition),
      else: :ok
  end

  defp preserve_direction(nil, _flow), do: :ok

  defp preserve_direction(predecessor, flow_definition) do
    original = if is_map(predecessor["outgoing_call"]), do: :outgoing, else: :incoming

    if flow_definition.direction == original do
      :ok
    else
      {:error,
       Error.new(:invalid_flow, "Call direction cannot be changed.",
         details: %{
           "path" => ["#{flow_definition.direction}_call"],
           "reason" => "cannot be changed after creation; create a new flow"
         }
       )}
    end
  end

  defp validate_draft(flow_definition, tenant_key, options) do
    errors = Enum.map(FlowDefinition.model_issues(flow_definition), &Error.to_public/1)

    with {:ok, duration} <-
           validate_support(
             flow_definition,
             tenant_key,
             Keyword.put(options, :draft_validation, true)
           ),
         do: {:ok, errors, recording_warnings(flow_definition, options), duration}
  end

  defp validate_support(flow_definition, tenant_key, options) do
    invocation_input = %{
      flow: %{id: flow_definition.resource_id, revision: flow_definition.revision},
      initial_variables: %{},
      transport: %{type: "web"}
    }

    with {:ok, invocation} <-
           CallInvocation.new(invocation_input,
             tenant_id: tenant_key,
             actor_id: "flow-validation",
             call_id: "flow-validation-call",
             room_id: "flow-validation-room"
           ),
         {:ok, plan} <- CallPlanCompiler.compile(flow_definition, invocation, options) do
      {:ok, plan.max_duration_ms}
    else
      {:error, %Error{} = error} -> {:error, error}
      {:error, _reason} -> {:error, :flow_validation_unavailable}
    end
  end

  # A writer can be disabled while storage is still available for playback.
  # Warnings never block publication.
  defp recording_warnings(flow_definition, options) do
    if flow_definition.media_policy.record_audio == true and not recording_available?(options) do
      [
        %{
          "code" => "recording_unavailable",
          "path" => ["media_policy", "record_audio"],
          "reason" =>
            "Recording was requested but this installation cannot record new calls. The call will proceed without being recorded."
        }
      ]
    else
      []
    end
  end

  defp recording_available?(options) do
    effective_recording?(
      Keyword.get(options, :recording_available, :inherit),
      Application.get_env(:vxpipe_calls, :recording_capture_available, :inherit),
      Vxpipe.Calls.CallRecordingStatus.configured_available?()
    )
  end

  @doc false
  def effective_recording?(:inherit, :inherit, storage?), do: storage?
  def effective_recording?(:inherit, capture?, _storage?), do: capture?
  def effective_recording?(override?, _capture?, _storage?), do: override?

  defp with_current_warnings(%FlowRevision{} = stored, options) do
    case FlowDefinition.new(stored.flow_definition,
           resource_id: stored.flow_id,
           revision: stored.revision
         ) do
      {:ok, flow_definition} ->
        %{stored | validation_warnings: recording_warnings(flow_definition, options)}

      {:error, _reason} ->
        stored
    end
  end

  defp participant_routes(flow_definition, tenant_key, options) do
    flow_definition.participants
    |> Enum.filter(fn {_ref, participant} ->
      participant.connection && participant.connection.service == :web
    end)
    |> Enum.map(fn {participant_ref, _participant} ->
      %ParticipantRoute{
        key: uuid(options),
        tenant_key: tenant_key,
        flow_id: flow_definition.resource_id,
        flow_revision: flow_definition.revision,
        participant_ref: participant_ref,
        published_at: nil
      }
    end)
    |> Enum.sort_by(& &1.participant_ref)
  end

  defp telephony_routes(flow_definition, tenant_key) do
    flow_definition.participants
    |> Enum.filter(fn {_ref, participant} -> inbound_telephony?(participant.connection) end)
    |> Enum.map(fn {participant_ref, participant} ->
      connection = participant.connection

      %TelephonyRoute{
        tenant_key: tenant_key,
        flow_id: flow_definition.resource_id,
        flow_revision: flow_definition.revision,
        participant_ref: participant_ref,
        service: connection.service,
        number: connection.number || connection.sip_credential_id,
        published_at: nil
      }
    end)
    |> Enum.sort_by(& &1.participant_ref)
  end

  defp inbound_telephony?(%{
         service: service,
         mode: :receive,
         admission: :start_call,
         number: number
       })
       when is_binary(service) and is_binary(number),
       do: true

  defp inbound_telephony?(%{
         service: service,
         mode: :receive,
         admission: :start_call,
         connection_type: "sip",
         sip_credential_id: id
       }),
       do: Vxpipe.CallEngine.Telephony.AsteriskAccount.matches?(service, id)

  defp inbound_telephony?(_connection), do: false

  defp telephony_scope({:tenant, tenant_key}) when is_binary(tenant_key), do: :ok
  defp telephony_scope(_invalid), do: {:error, :invalid_telephony_route}

  defp compiled_metadata(flow_definition) do
    participants =
      flow_definition.participants
      |> Map.delete("__entry__")
      |> Map.new(fn {ref, participant} ->
        connection =
          if participant.connection do
            connection_metadata(participant.connection)
          end

        {ref,
         %{
           "kind" => Atom.to_string(participant.kind),
           "connection" => connection
         }}
      end)

    %{
      "entry_caller" => flow_definition.entry_caller,
      "entry_receiver" => flow_definition.entry_receiver,
      "direction" => Atom.to_string(flow_definition.direction),
      "ring_timeout_ms" => flow_definition.ring_timeout_ms,
      "participants" => participants,
      "schema_version" => flow_definition.schema_version
    }
    |> maybe_put("phone_handler", phone_handler_metadata(flow_definition.phone_handler))
  end

  defp phone_handler_metadata(nil), do: nil
  defp phone_handler_metadata(handler), do: maybe_put(%{}, "fallback", handler.fallback)

  defp connection_metadata(connection) do
    %{
      "admission" => Atom.to_string(connection.admission),
      "mode" => Atom.to_string(connection.mode),
      "service" => connection_service(connection.service)
    }
    |> maybe_put("connection_type", connection.connection_type)
    |> maybe_put("sip_credential_id", connection.sip_credential_id)
    |> maybe_put("number", connection.number)
    |> maybe_put("ring_timeout_ms", connection.ring_timeout_ms)
    |> maybe_put("number_from_variable", number_source(connection.number_from_variable))
  end

  defp connection_service(:web), do: "web"
  defp connection_service(service) when is_binary(service), do: service

  defp number_source(nil), do: nil

  defp number_source(source) do
    %{"section" => source.section, "variable" => source.variable}
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp source_digest(flow_definition) do
    flow_definition
    |> JSON.encode!()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  defp public_source(flow_definition) do
    case PrivateMaterial.path(flow_definition) do
      nil ->
        :ok

      path ->
        {:error,
         Error.new(:private_flow_material, "The flow contains private material.",
           details: %{"path" => path, "reason" => "must not contain credentials or secrets"}
         )}
    end
  end

  defp json_safe(flow_definition) do
    try do
      flow_definition
      |> JSON.encode!()
      |> JSON.decode()
    rescue
      _error -> {:error, :invalid_flow_source}
    end
  end

  defp now(options), do: Keyword.get_lazy(options, :now, &DateTime.utc_now/0)

  defp uuid(options) do
    options
    |> Keyword.get(:uuid_generator, &PublicId.uuid/0)
    |> then(& &1.())
  end
end
