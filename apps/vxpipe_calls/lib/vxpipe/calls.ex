defmodule Vxpipe.Calls do
  @moduledoc "Database-neutral application workflows for durable call control-plane data."

  @doc "Locates retained recovery evidence for an exact inbound carrier terminal event."
  def find_caller_recovery(
        scope,
        %Vxpipe.CallEngine.Telephony.Event{provider: :telnyx, kind: :ended} = event,
        options
      ) do
    with :ok <- Vxpipe.Calls.ProviderAuth.owner(scope),
         {:ok, repository} <- Vxpipe.Calls.Repositories.fetch(options, :call_repository) do
      Vxpipe.Calls.Repositories.call(repository, :find_caller_recovery, [scope, event])
    end
  end

  @doc "Marks expired durable carrier attempts unresolved without issuing commands or acknowledging cleanup."
  def expire_caller_recoveries(%DateTime{} = now, limit, options) when limit in 1..100 do
    with {:ok, {module, context}} <- Vxpipe.Calls.Repositories.fetch(options, :call_repository) do
      if Code.ensure_loaded?(module) and function_exported?(module, :expire_caller_recoveries, 3),
        do: module.expire_caller_recoveries(context, now, limit),
        else: {:ok, 0}
    end
  end

  @announcement_entries for phase <- [:announcement_requested, :transfer_announcement_requested],
                            reason <- [
                              :agent_unavailable,
                              :speech_to_text_unavailable,
                              :text_to_speech_unavailable,
                              :media_process_lost
                            ],
                            do: {phase, reason}
  @recovery_entries @announcement_entries ++
                      [
                        :transfer_announcement_requested,
                        :transfer_announcement_completed,
                        :transfer_announcement_failed,
                        :transfer_announcement_unknown,
                        :transfer_requested,
                        :transfer_bridged,
                        :transfer_failed,
                        :transfer_busy,
                        :transfer_rejected,
                        :transfer_unanswered,
                        :transfer_unknown,
                        :transfer_abandoned,
                        :announcement_requested,
                        :announcement_completed,
                        :announcement_failed,
                        :announcement_unknown,
                        :hangup_requested,
                        :carrier_ended,
                        :carrier_unknown
                      ]

  defguardp valid_recovery_entry(entry)
            when entry in @recovery_entries or
                   (is_tuple(entry) and tuple_size(entry) == 3 and elem(entry, 0) == :timed and
                      elem(entry, 1) in @recovery_entries and is_integer(elem(entry, 2)) and
                      elem(entry, 2) >= 0)

  @doc "Records exact-leg recovery evidence for an authenticated inbound call."
  def record_caller_recovery(
        %Vxpipe.Calls.TelephonyAdmissionClaim{} = claim,
        entry,
        command_id,
        %DateTime{} = deadline,
        options
      )
      when valid_recovery_entry(entry) and
             is_binary(command_id) and byte_size(command_id) in 1..160 do
    with {:ok, repository} <- Vxpipe.Calls.Repositories.fetch(options, :call_repository) do
      Vxpipe.Calls.Repositories.call(repository, :record_caller_recovery, [
        claim,
        entry,
        command_id,
        deadline
      ])
    end
  end

  @doc "Internal bounded recovery scan; cursors and cleanup ownership are not public API inputs."
  def scan_call_cleanup(cursor \\ nil, limit \\ 100, options \\ []),
    do: Vxpipe.Calls.CallCleanupScan.scan(cursor, limit, options)

  @doc "Persists trusted exact-incarnation cleanup acknowledgement; never accepts caller terminal reasons."
  def complete_call_cleanup(binding, completed_at, options \\ []),
    do: Vxpipe.Calls.CallCleanupCompletion.complete(binding, completed_at, options)

  @doc "Binds an existing admission to one incarnation, returning whether startup may proceed."
  def bind_call_admission(subject, incarnation_id, options \\ []),
    do: Vxpipe.Calls.CallAdmissionBinding.bind(subject, incarnation_id, options)

  @doc """
  Reserves Gateway cleanup ownership while binding a fresh admission.

  Returns `{:ok, decision, reservation, subject}`. Only `reservation: :new`
  permits creation of the cleanup tracker; `:existing` must reuse the original
  tracker and never replace lost cleanup evidence. Binding does not start a call.
  """
  def bind_managed_call_admission(subject, incarnation_id, options \\ []),
    do: Vxpipe.Calls.CallAdmissionBinding.bind_managed(subject, incarnation_id, options)

  @doc "Persists cancellation intent; runtime cleanup is a separate workflow."
  def request_call_hangup(actor, tenant_key, call_id, options \\ []),
    do: Vxpipe.Calls.CallHangups.request(actor, tenant_key, call_id, options)

  @doc "Applies one scoped machine update to an existing call."
  defdelegate patch_variables(token, tenant, call_id, body, key, options),
    to: Vxpipe.Calls.VariablePatches,
    as: :patch

  @doc "Completes the operator-bound request identified by the webhook ID."
  defdelegate respond_to_data_request(token, request_id, body, options),
    to: Vxpipe.Calls.VariablePatches,
    as: :respond

  def authorize_call_management(actor),
    do: Vxpipe.Calls.CallManagementAuthorization.authorize(actor)

  def authorize_call_management(actor, tenant_key),
    do: Vxpipe.Calls.CallManagementAuthorization.authorize(actor, tenant_key)

  def claim_call(actor, tenant_key, flow_id, variables, to, idempotency_key, options \\ []),
    do:
      Vxpipe.Calls.CallClaims.claim(
        actor,
        tenant_key,
        flow_id,
        variables,
        to,
        idempotency_key,
        options
      )

  def issue_call_join_token(actor, tenant_key, call_id, participant_key \\ nil, options \\ []),
    do:
      Vxpipe.Calls.Admissions.issue_call_token(
        actor,
        tenant_key,
        call_id,
        participant_key,
        options
      )

  def mark_outgoing_call_started(call, incarnation_id, started_at, options \\ []),
    do: Vxpipe.Calls.OutgoingCalls.mark_started(call, incarnation_id, started_at, options)

  def mark_outgoing_call_failed(call, reason, options \\ []),
    do: Vxpipe.Calls.OutgoingCalls.mark_failed(call, reason, options)

  def claim_outgoing_call(
        principal,
        flow_id,
        initial_variables,
        idempotency_key,
        options \\ []
      ),
      do:
        Vxpipe.Calls.OutgoingCalls.claim(
          principal,
          flow_id,
          initial_variables,
          nil,
          idempotency_key,
          options
        )

  @doc "Claims an outgoing call that dials `to` (E.164), required when the callee has no fixed number."
  def claim_outgoing_call(
        principal,
        flow_id,
        initial_variables,
        to,
        idempotency_key,
        options
      ),
      do:
        Vxpipe.Calls.OutgoingCalls.claim(
          principal,
          flow_id,
          initial_variables,
          to,
          idempotency_key,
          options
        )

  alias Vxpipe.Calls.{
    Administration,
    Admissions,
    Archives,
    Artifacts,
    AudioQualityReports,
    BillingEnrichments,
    CallReadAccess,
    CallDetailsInspections,
    CallDetailsFinalization,
    CallDetailsPublications,
    DemoSetup,
    Flows,
    Inspections,
    OperatorAdministration,
    OperatorLoginChallenges,
    PublicationFinalizers,
    PublicationWorkers,
    TelephonyAdmissions,
    UsageProjections
  }

  def prepare_configured_sample(actor, config, options \\ []),
    do: Vxpipe.Calls.ConfiguredSamples.prepare(actor, config, options)

  def prepare_sample_transfer(actor, config, tenant_key, call_id, options \\ []),
    do: Vxpipe.Calls.ConfiguredSamples.transfer(actor, config, tenant_key, call_id, options)

  def install_demo_samples(actor, tenant_key, options \\ []),
    do: Vxpipe.Calls.DemoSamples.install(actor, tenant_key, options)

  def complete_demo_onboarding(actor, key), do: Vxpipe.Calls.DemoSetup.complete(actor, key, [])

  def ensure_demo_tenant(authority, options \\ []),
    do: DemoSetup.ensure_tenant(authority, options)

  def issue_operator_login_challenge(verifier_secret, options \\ []),
    do: OperatorLoginChallenges.issue(verifier_secret, options)

  def consume_operator_login_challenge(token, code, verifier_secret, options \\ []),
    do: OperatorLoginChallenges.consume(token, code, verifier_secret, options)

  def list_providers(authority, tenant_key, capability, options \\ []),
    do: Vxpipe.Calls.ProviderCatalog.providers(authority, tenant_key, capability, options)

  def list_services(authority, tenant_key, capability \\ nil, options \\ []),
    do: Vxpipe.Calls.ServiceCatalog.list(authority, tenant_key, capability, options)

  def list_provider_models(authority, tenant_key, provider, capability, options \\ []),
    do: Vxpipe.Calls.ProviderCatalog.models(authority, tenant_key, provider, capability, options)

  def voice_catalog(authority, tenant_key, scope, operation, query, options \\ []),
    do: Vxpipe.Calls.VoiceCatalog.request(authority, tenant_key, scope, operation, query, options)

  def voice_summaries(authority, tenant_key, flow_id, revision, options \\ []),
    do:
      Vxpipe.Calls.FlowVoiceSummaries.list(
        authority,
        tenant_key,
        flow_id,
        revision,
        options
      )

  def list_operator_tenants(authority, options \\ []),
    do: OperatorAdministration.list_tenants(authority, options)

  def search_operator_tenants(principal, options \\ []),
    do: Vxpipe.Calls.TenantDirectory.search(principal, options)

  def authorize_tenant_discovery(principal),
    do: Vxpipe.Calls.TenantDirectory.authorize(principal)

  def tenant_navigation(principal, options \\ []),
    do: Vxpipe.Calls.TenantDirectory.navigation(principal, options)

  def fetch_visible_tenant(principal, key, options \\ []),
    do: Vxpipe.Calls.TenantDirectory.fetch(principal, key, options)

  def fetch_tenant_dashboard(principal, key, options \\ []),
    do: Vxpipe.Calls.TenantDashboard.fetch(principal, key, options)

  def authorize_flows(authority, action),
    do: Vxpipe.Calls.FlowAuthorization.authorize(authority, action)

  def authorize_flows(authority, action, tenant_key),
    do: Vxpipe.Calls.FlowAuthorization.authorize(authority, action, tenant_key)

  def list_operator_flows(authority, tenant_key, options \\ []),
    do: OperatorAdministration.list_flows(authority, tenant_key, options)

  def fetch_operator_flow(authority, tenant_key, id, options \\ []),
    do: Vxpipe.Calls.OperatorFlows.fetch(authority, tenant_key, id, options)

  def list_flow_editor_lookups(authority, tenant_key, options \\ []),
    do: Vxpipe.Calls.FlowEditorLookups.list(authority, tenant_key, options)

  def list_operator_calls(authority, tenant_key, options \\ []),
    do: OperatorAdministration.list_calls(authority, tenant_key, options)

  def fetch_operator_call(authority, tenant_key, call_id, options \\ []),
    do: OperatorAdministration.fetch_call_context(authority, tenant_key, call_id, options)

  def list_operator_service_bindings(authority, scope, options \\ []),
    do: Vxpipe.Calls.OperatorServiceBindings.list(authority, scope, options)

  def get_operator_service_binding(authority, scope, provider, name, options \\ []),
    do: Vxpipe.Calls.OperatorServiceBindings.get(authority, scope, provider, name, options)

  def delete_operator_credential(authority, owner, id, options \\ []),
    do: OperatorAdministration.delete_credential(authority, owner, id, options)

  def list_operator_services(authority, tenant_key, options \\ []),
    do: OperatorAdministration.list_services(authority, tenant_key, options)

  def create_operator_credential(
        authority,
        tenant_key,
        provider,
        name,
        auth_kind,
        payload,
        options \\ []
      ),
      do:
        OperatorAdministration.create_credential(
          authority,
          tenant_key,
          provider,
          name,
          auth_kind,
          payload,
          options
        )

  def validate_operator_credential(
        authority,
        owner,
        provider,
        name,
        auth_kind,
        payload,
        options \\ []
      ),
      do:
        OperatorAdministration.validate_credential(
          authority,
          owner,
          provider,
          name,
          auth_kind,
          payload,
          options
        )

  def validate_saved_operator_credential(authority, owner, id, changes, options \\ []),
    do: OperatorAdministration.validate_saved_credential(authority, owner, id, changes, options)

  def update_operator_credential(
        authority,
        tenant_key,
        credential_id,
        provider,
        auth_kind,
        payload,
        options \\ []
      ),
      do:
        OperatorAdministration.update_credential(
          authority,
          tenant_key,
          credential_id,
          provider,
          auth_kind,
          payload,
          options
        )

  def bootstrap_operator_api_key(options \\ []),
    do: Vxpipe.Calls.OperatorApiKeys.bootstrap(options)

  def replace_operator_api_key(options \\ []),
    do: Vxpipe.Calls.OperatorApiKeys.replace(options)

  def revoke_operator_api_key(id, options \\ []),
    do: Vxpipe.Calls.OperatorApiKeys.revoke(id, options)

  def authenticate_operator(secret, options \\ []),
    do: Vxpipe.Calls.OperatorApiKeys.authenticate(secret, options)

  def bootstrap_tenant(name, scopes, options \\ []),
    do: Administration.bootstrap_tenant(name, scopes, options)

  def issue_api_key(tenant_key, name, scopes, options \\ []),
    do: Administration.issue_api_key(tenant_key, name, scopes, options)

  def authenticate(tenant_key, secret, required_scope, options \\ []),
    do: Administration.authenticate(tenant_key, secret, required_scope, options)

  def authenticate_api_key(secret, options \\ []),
    do: Vxpipe.Calls.ApiKeyAuthentication.authenticate(secret, options)

  def revoke_api_key(tenant_key, api_key_id, options \\ []),
    do: Administration.revoke_api_key(tenant_key, api_key_id, options)

  def save_flow(tenant_key, flow_definition, options \\ []),
    do: Flows.save(tenant_key, flow_definition, options)

  def save_authorized_flow(authority, tenant_key, flow_definition, options \\ []),
    do: Vxpipe.Calls.FlowAuthoring.save(authority, tenant_key, flow_definition, options)

  def publish_authorized_flow(authority, tenant_key, id, revision, options \\ []),
    do: Vxpipe.Calls.FlowAuthoring.publish(authority, tenant_key, id, revision, options)

  def fetch_flow(tenant_key, flow_id, revision, options \\ []),
    do: Flows.fetch(tenant_key, flow_id, revision, options)

  def publish_flow(tenant_key, flow_id, revision, options \\ []),
    do: Flows.publish(tenant_key, flow_id, revision, options)

  def resolve_participant_route(tenant_key, route_key, options \\ []),
    do: Flows.resolve_route(tenant_key, route_key, options)

  def resolve_telephony_route(scope, service, number, options \\ []),
    do: Flows.resolve_telephony_route(scope, service, number, options)

  def prepare_call(principal, participant_key, initial_variables, options \\ []),
    do: Admissions.prepare(principal, participant_key, initial_variables, options)

  def fetch_call(tenant_key, call_id, options \\ []),
    do: Admissions.fetch(tenant_key, call_id, options)

  def issue_join_token(principal, call_id, participant_key, options \\ []),
    do: Admissions.issue_token(principal, call_id, participant_key, options)

  def claim_join_token(secret, expected_scope, options \\ []),
    do: Admissions.claim_token(secret, expected_scope, options)

  def release_admission(claim, options \\ []), do: Admissions.release(claim, options)

  def mark_call_started(claim, incarnation_id, started_at, options \\ []),
    do: Admissions.mark_started(claim, incarnation_id, started_at, options)

  def mark_call_failed(claim, reason, options \\ []),
    do: Admissions.mark_failed(claim, reason, options)

  def claim_incoming_telephony(scope, service, event, options \\ []),
    do: TelephonyAdmissions.claim_incoming(scope, service, event, options)

  def mark_incoming_telephony_started(claim, incarnation_id, started_at, options \\ []),
    do: TelephonyAdmissions.mark_started(claim, incarnation_id, started_at, options)

  def mark_incoming_telephony_failed(claim, reason, options \\ []),
    do: TelephonyAdmissions.mark_failed(claim, reason, options)

  def archive_variable_snapshot(snapshot, options \\ []),
    do: Archives.store_variable_snapshot(snapshot, options)

  def archive_call_fact(fact, options \\ []),
    do: Archives.store_call_fact(fact, options)

  def archive_call_artifact(artifact, options \\ []),
    do: Artifacts.store(artifact, options)

  def store_usage_observation(observation, options \\ []),
    do: UsageProjections.store(observation, options)

  def fetch_variable_snapshots(principal, call_id, options \\ []),
    do: Archives.fetch_variable_snapshots(principal, call_id, options)

  def fetch_call_facts(principal, call_id, options \\ []),
    do: Archives.fetch_call_facts(principal, call_id, options)

  def fetch_call_artifacts(principal, call_id, options \\ []),
    do: Artifacts.fetch(principal, call_id, options)

  def fetch_call_artifact(principal, call_id, artifact_id, options \\ []),
    do: Artifacts.fetch_one(principal, call_id, artifact_id, options)

  def fetch_usage_report(principal, call_id, options \\ []),
    do: UsageProjections.fetch_report(principal, call_id, options)

  def archive_audio_quality(record, options \\ []),
    do: AudioQualityReports.store(record, options)

  def fetch_audio_quality(authority, call_id, options \\ []),
    do: AudioQualityReports.fetch(authority, call_id, options)

  def fetch_latency_report(authority, call_id, options \\ []),
    do: Vxpipe.Calls.LatencyReports.fetch(authority, call_id, options)

  def fetch_latency_turns(authority, call_id, run_id, options \\ []),
    do: Vxpipe.Calls.LatencyReports.turns(authority, call_id, run_id, options)

  def operator_call_access(authority, tenant_key),
    do: CallReadAccess.for_operator(authority, tenant_key)

  def user_call_access(principal, tenant_key),
    do: CallReadAccess.for_user(principal, tenant_key)

  def enrich_usage_billing(principal, call_id, options \\ []),
    do: BillingEnrichments.enrich(principal, call_id, options)

  def reserve_call_details(tenant_key, call_id, snapshot, options \\ []),
    do: CallDetailsPublications.reserve(tenant_key, call_id, snapshot, options)

  def mark_call_details_published(tenant_key, call_id, publication_id, object, options \\ []),
    do:
      CallDetailsPublications.mark_published(tenant_key, call_id, publication_id, object, options)

  def publish_call_details(tenant_key, call_id, snapshot, options \\ []),
    do: PublicationWorkers.start(tenant_key, call_id, snapshot, options)

  def list_pending_call_details(limit, options \\ []),
    do: CallDetailsPublications.list_pending(limit, options)

  def resume_call_details(publication, options \\ []),
    do: PublicationWorkers.resume(publication, options)

  def assess_call_details(tenant_key, call_id, assessed_at, options \\ []),
    do: CallDetailsFinalization.assess(tenant_key, call_id, assessed_at, options)

  def finalize_call_details(tenant_key, call_id, options \\ []),
    do: PublicationFinalizers.start(tenant_key, call_id, options)

  def list_call_details(principal, call_id, options \\ []),
    do: CallDetailsInspections.list(principal, call_id, options)

  def fetch_call_details(principal, call_id, publication_id, options \\ []),
    do: CallDetailsInspections.fetch(principal, call_id, publication_id, options)

  def fetch_call_history(principal, call_id, options \\ []),
    do: Archives.fetch_call_history(principal, call_id, options)

  def list_calls(principal, options \\ []), do: Inspections.list_calls(principal, options)

  def inspect_call(principal, call_id, options \\ []),
    do: Inspections.inspect_call(principal, call_id, options)

  def inspect_live_call(principal, call_id, options \\ []),
    do: Inspections.inspect_live_call(principal, call_id, options)
end
