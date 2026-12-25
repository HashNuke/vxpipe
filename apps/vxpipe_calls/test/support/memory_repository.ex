defmodule Vxpipe.Calls.TestMemoryRepository do
  use Agent

  alias Vxpipe.Calls.TelephonyAdmissionClaim

  def start_link(_options) do
    Agent.start_link(fn ->
      %{
        tenants: %{},
        keys: %{},
        flows: %{},
        next_flow_id: 1,
        published_specs: %{},
        routes: %{},
        telephony_routes: [],
        voice_summaries: %{},
        calls: %{},
        tokens: %{},
        admissions: %{},
        telephony_event_claims: %{},
        telephony_leg_claims: %{}
      }
    end)
  end

  def credential_repository(agent), do: {__MODULE__, agent}
  def flow_repository(agent), do: {__MODULE__, agent}
  def call_repository(agent), do: {__MODULE__, agent}

  defdelegate request_call_hangup(agent, tenant, id, now),
    to: Vxpipe.Calls.TestMemoryCallHangup,
    as: :request

  defdelegate bind_managed_call_admission(agent, subject, incarnation),
    to: Vxpipe.Calls.TestMemoryAdmissionBinding,
    as: :bind_managed

  defdelegate bind_call_admission(agent, subject, incarnation),
    to: Vxpipe.Calls.TestMemoryAdmissionBinding,
    as: :bind

  def create_tenant(agent, tenant) do
    Agent.get_and_update(agent, fn state ->
      if Map.has_key?(state.tenants, tenant.key),
        do: {{:error, :tenant_key_conflict}, state},
        else: {{:ok, tenant}, %{state | tenants: Map.put(state.tenants, tenant.key, tenant)}}
    end)
  end

  def bootstrap_tenant(agent, tenant, api_key) do
    Agent.get_and_update(agent, fn state ->
      if Map.has_key?(state.tenants, tenant.key) do
        {{:error, :tenant_key_conflict}, state}
      else
        keys = Map.put(state.keys, {tenant.key, api_key.id}, api_key)

        {{:ok, {tenant, api_key}},
         %{state | tenants: Map.put(state.tenants, tenant.key, tenant), keys: keys}}
      end
    end)
  end

  def insert_api_key(agent, tenant_key, api_key) do
    Agent.get_and_update(agent, fn state ->
      cond do
        not Map.has_key?(state.tenants, tenant_key) ->
          {{:error, :tenant_not_found}, state}

        Map.has_key?(state.keys, {tenant_key, api_key.id}) ->
          {{:error, :api_key_id_conflict}, state}

        true ->
          {{:ok, api_key},
           %{state | keys: Map.put(state.keys, {tenant_key, api_key.id}, api_key)}}
      end
    end)
  end

  def fetch_tenant(agent, tenant_key) do
    Agent.get(agent, fn state -> Map.fetch(state.tenants, tenant_key) end)
  end

  def fetch_api_key(agent, tenant_key, digest) do
    Agent.get(agent, fn state ->
      Enum.find_value(state.keys, {:error, :not_found}, fn
        {{^tenant_key, _id}, %{digest: ^digest} = api_key} -> {:ok, api_key}
        _entry -> nil
      end)
    end)
  end

  def revoke_api_key(agent, tenant_key, api_key_id, revoked_at) do
    Agent.get_and_update(agent, fn state ->
      case Map.fetch(state.keys, {tenant_key, api_key_id}) do
        {:ok, api_key} ->
          revoked = %{api_key | revoked_at: api_key.revoked_at || revoked_at}

          {{:ok, revoked},
           %{state | keys: Map.put(state.keys, {tenant_key, api_key_id}, revoked)}}

        :error ->
          {{:error, :not_found}, state}
      end
    end)
  end

  def fetch_api_key_by_digest(agent, digest) do
    Agent.get(agent, fn state ->
      case state.keys |> Map.values() |> Enum.filter(&(&1.digest == digest)) |> Enum.take(2) do
        [] -> {:error, :not_found}
        [key] -> {:ok, key}
        [_first, _second] -> {:error, :ambiguous_api_key}
      end
    end)
  end

  def allocate_id(agent) do
    Agent.get_and_update(agent, fn state ->
      {{:ok, Integer.to_string(state.next_flow_id)},
       %{state | next_flow_id: state.next_flow_id + 1}}
    end)
  end

  def participant_key_floor(agent, tenant_key, flow_id, through_revision) do
    Agent.get(agent, fn state ->
      floor =
        for {number, revision} <- Map.get(state.flows, {tenant_key, flow_id}, %{}),
            number <= through_revision,
            reduce: 0 do
          high ->
            max(high, Vxpipe.Calls.FlowKeySequence.floor(revision.flow_definition))
        end

      {:ok, floor}
    end)
  end

  def next_revision(agent, tenant_key, flow_id) do
    Agent.get(agent, fn state ->
      revisions = Map.get(state.flows, {tenant_key, flow_id}, %{})
      {:ok, revisions |> Map.keys() |> Enum.max(fn -> 0 end) |> Kernel.+(1)}
    end)
  end

  def insert_revision(agent, tenant_key, revision, routes, renames \\ %{}) do
    Agent.get_and_update(agent, fn state ->
      key = {tenant_key, revision.flow_id}
      revisions = Map.get(state.flows, key, %{})

      if Map.has_key?(revisions, revision.revision) do
        {{:error, :revision_conflict}, state}
      else
        flows =
          Map.put(state.flows, key, Map.put(revisions, revision.revision, revision))

        route_records =
          Map.new(routes, fn route ->
            {route.key, route}
          end)

        kept_keys =
          Enum.map(
            Vxpipe.Calls.FlowVoiceSummaries.voice_fields(revision.flow_definition),
            & &1.field_key
          )

        summaries =
          Vxpipe.Calls.TestMemoryVoiceSummaries.moved(
            state.voice_summaries,
            key,
            renames,
            kept_keys
          )

        {{:ok, %{revision | routes: routes}},
         %{
           state
           | flows: flows,
             voice_summaries: summaries,
             routes: Map.merge(state.routes, route_records),
             telephony_routes: state.telephony_routes ++ revision.telephony_routes
         }}
      end
    end)
  end

  def fetch_revision(agent, tenant_key, flow_id, revision_number) do
    Agent.get(agent, fn state ->
      with {:ok, revisions} <- Map.fetch(state.flows, {tenant_key, flow_id}),
           {:ok, revision} <- Map.fetch(revisions, revision_number) do
        routes = routes_for(state, tenant_key, flow_id, revision_number)

        telephony_routes =
          telephony_routes_for(state, tenant_key, flow_id, revision_number)

        {:ok, %{revision | routes: routes, telephony_routes: telephony_routes}}
      else
        :error -> {:error, :not_found}
      end
    end)
  end

  def fetch_voice_summaries(agent, tenant_key, flow_id),
    do: Vxpipe.Calls.TestMemoryVoiceSummaries.fetch(agent, tenant_key, flow_id)

  def upsert_voice_summary(agent, tenant_key, flow_id, revision, entry),
    do:
      Vxpipe.Calls.TestMemoryVoiceSummaries.upsert(
        agent,
        tenant_key,
        flow_id,
        revision,
        entry
      )

  def fetch_published_revision(agent, tenant_key, flow_id) do
    selected =
      Agent.get(agent, fn state ->
        case Map.fetch(state.flows, {tenant_key, flow_id}) do
          :error ->
            {:error, :not_found}

          {:ok, _revisions} ->
            case Map.fetch(state.published_specs, {tenant_key, flow_id}) do
              {:ok, revision} -> {:ok, revision}
              :error -> {:error, :flow_not_published}
            end
        end
      end)

    with {:ok, revision} <- selected,
         do: fetch_revision(agent, tenant_key, flow_id, revision)
  end

  def fetch_call_by_key(agent, tenant, key), do: fetch_outgoing_by_key(agent, tenant, key)
  def claim_call(agent, call, authorize), do: claim_outgoing_call(agent, call, authorize)

  def fetch_outgoing_by_key(agent, tenant_key, key) do
    Agent.get(agent, fn state ->
      Enum.find_value(state.calls, {:error, :not_found}, fn
        {{^tenant_key, _id}, %{idempotency_key: ^key} = call} -> {:ok, call}
        _entry -> nil
      end)
    end)
  end

  def mark_outgoing_call_started(agent, expected, incarnation, started) do
    project_outgoing(agent, expected, fn
      %{state: :admitting} = call ->
        {:ok, %{call | state: :running, incarnation_id: incarnation, started_at: started}}

      %{state: state, incarnation_id: ^incarnation} = call when state in [:running, :ended] ->
        {:ok, call}

      _call ->
        {:error, :outgoing_start_conflict}
    end)
  end

  def mark_outgoing_call_failed(agent, expected, reason, ended) do
    project_outgoing(agent, expected, fn
      %{state: state} = call when state in [:admitting, :running] ->
        {:ok, %{call | state: :failed, terminal_reason: reason, ended_at: ended}}

      call ->
        {:ok, call}
    end)
  end

  defp project_outgoing(agent, expected, operation) do
    Agent.get_and_update(agent, fn state ->
      key = {expected.tenant_key, expected.id}

      result =
        case Map.fetch(state.calls, key) do
          {:ok, %{plan_digest: digest} = call} when digest == expected.plan_digest ->
            operation.(call)

          {:ok, _call} ->
            {:error, :outgoing_call_mismatch}

          :error ->
            {:error, :not_found}
        end

      case result do
        {:ok, call} -> {result, %{state | calls: Map.put(state.calls, key, call)}}
        error -> {error, state}
      end
    end)
  end

  def claim_outgoing_call(agent, call, authorize) do
    with {:ok, :authorized} <- authorize.() do
      Agent.get_and_update(agent, fn state ->
        existing =
          Enum.find_value(state.calls, fn
            {{tenant, _id}, %{idempotency_key: key} = stored}
            when tenant == call.tenant_key and not is_nil(key) and key == call.idempotency_key ->
              stored

            _entry ->
              nil
          end)

        cond do
          existing && existing.idempotency_digest == call.idempotency_digest ->
            {{:duplicate, existing}, state}

          existing ->
            {{:error, :idempotency_conflict}, state}

          Map.has_key?(state.calls, {call.tenant_key, call.id}) ->
            {{:error, :call_id_conflict}, state}

          true ->
            {{:ok, call},
             %{state | calls: Map.put(state.calls, {call.tenant_key, call.id}, call)}}
        end
      end)
    end
  end

  def update_validation_errors(agent, tenant_key, flow_id, number, errors) do
    Agent.get_and_update(agent, fn state ->
      with {:ok, revisions} <- Map.fetch(state.flows, {tenant_key, flow_id}),
           {:ok, revision} <- Map.fetch(revisions, number) do
        revised = Map.put(revisions, number, %{revision | validation_errors: errors})
        {:ok, %{state | flows: Map.put(state.flows, {tenant_key, flow_id}, revised)}}
      else
        :error -> {{:error, :not_found}, state}
      end
    end)
  end

  def publish_revision(agent, tenant_key, flow_id, revision_number, published_at) do
    Agent.get_and_update(agent, fn state ->
      with {:ok, revisions} <- Map.fetch(state.flows, {tenant_key, flow_id}),
           {:ok, revision} <- Map.fetch(revisions, revision_number) do
        routes =
          Map.new(state.routes, fn {route_key, route} ->
            same_flow? =
              route.tenant_key == tenant_key and route.flow_id == flow_id

            route =
              cond do
                same_flow? and route.flow_revision == revision_number ->
                  %{route | published_at: published_at}

                same_flow? ->
                  %{route | published_at: nil}

                true ->
                  route
              end

            {route_key, route}
          end)

        telephony_routes =
          Enum.map(state.telephony_routes, fn route ->
            same_flow? =
              route.tenant_key == tenant_key and route.flow_id == flow_id

            cond do
              same_flow? and route.flow_revision == revision_number ->
                %{route | published_at: published_at}

              same_flow? ->
                %{route | published_at: nil}

              true ->
                route
            end
          end)

        published = %{revision | published_at: revision.published_at || published_at}

        flows =
          Map.put(
            state.flows,
            {tenant_key, flow_id},
            Map.put(revisions, revision_number, published)
          )

        result_routes =
          routes_for(%{state | routes: routes}, tenant_key, flow_id, revision_number)

        result_telephony_routes =
          telephony_routes_for(
            %{state | telephony_routes: telephony_routes},
            tenant_key,
            flow_id,
            revision_number
          )

        {{:ok,
          %{
            published
            | routes: result_routes,
              telephony_routes: result_telephony_routes
          }},
         %{
           state
           | flows: flows,
             published_specs:
               Map.put(state.published_specs, {tenant_key, flow_id}, revision_number),
             routes: routes,
             telephony_routes: telephony_routes
         }}
      else
        :error -> {{:error, :not_found}, state}
      end
    end)
  end

  def resolve_route(agent, tenant_key, route_key) do
    Agent.get(agent, fn state ->
      case Map.fetch(state.routes, route_key) do
        {:ok, %{tenant_key: ^tenant_key, published_at: %DateTime{}} = route} -> {:ok, route}
        _missing_or_draft -> {:error, :route_unavailable}
      end
    end)
  end

  def resolve_telephony_route(agent, scope, service, number) do
    Agent.get(agent, fn state ->
      matches =
        Enum.filter(state.telephony_routes, fn route ->
          route.service == service and route.number == number and
            match_scope?(route, scope) and match?(%DateTime{}, route.published_at)
        end)

      case matches do
        [route] -> {:ok, route}
        _none_or_ambiguous -> {:error, :route_unavailable}
      end
    end)
  end

  def stored_api_keys(agent) do
    Agent.get(agent, &Map.values(&1.keys))
  end

  def insert_prepared_call(agent, call, token) do
    Agent.get_and_update(agent, fn state ->
      cond do
        Map.has_key?(state.calls, {call.tenant_key, call.id}) ->
          {{:error, :call_id_conflict}, state}

        Map.has_key?(state.tokens, token.digest) ->
          {{:error, :join_token_conflict}, state}

        true ->
          next_state = %{
            state
            | calls: Map.put(state.calls, {call.tenant_key, call.id}, call),
              tokens: Map.put(state.tokens, token.digest, token)
          }

          {{:ok, call, token}, next_state}
      end
    end)
  end

  def fetch_call(agent, tenant_key, call_id) do
    Agent.get(agent, fn state -> Map.fetch(state.calls, {tenant_key, call_id}) end)
  end

  def claim_incoming_telephony(agent, claim, authorize) do
    if TelephonyAdmissionClaim.valid_service?(claim),
      do: claim_telephony(agent, claim, authorize),
      else: {:error, :telephony_service_mismatch}
  end

  defp claim_telephony(agent, claim, authorize) do
    Agent.get_and_update(agent, fn state ->
      event_key =
        {claim.call.tenant_key, claim.service_id, claim.provider, claim.provider_event_id}

      leg_key =
        {claim.call.tenant_key, claim.service_id, claim.provider, claim.provider_call_leg_id}

      case {
        Map.fetch(state.telephony_event_claims, event_key),
        Map.fetch(state.telephony_leg_claims, leg_key)
      } do
        {{:ok, existing}, _leg} ->
          if TelephonyAdmissionClaim.same_leg?(existing, claim) do
            {{:duplicate, current_claim(state, existing)}, state}
          else
            {{:error, :telephony_leg_conflict}, state}
          end

        {:error, {:ok, existing}} ->
          if TelephonyAdmissionClaim.same_leg?(existing, claim) do
            {{:duplicate, current_claim(state, existing)}, state}
          else
            {{:error, :telephony_leg_conflict}, state}
          end

        {:error, :error} ->
          case authorize.() do
            {:ok, :authorized} -> insert_incoming_claim(state, event_key, leg_key, claim)
            {:error, _reason} = error -> {error, state}
          end
      end
    end)
  end

  def mark_incoming_telephony_started(agent, claim, incarnation_id, started_at) do
    update_telephony_claim(agent, claim, fn current ->
      case current.call do
        %{state: :admitting} = call ->
          {:ok,
           %{
             current
             | call: %{
                 call
                 | state: :running,
                   incarnation_id: incarnation_id,
                   started_at: started_at
               }
           }}

        %{state: :running, incarnation_id: ^incarnation_id} ->
          {:ok, current}

        _call ->
          {:error, :call_unavailable}
      end
    end)
  end

  def mark_incoming_telephony_failed(agent, claim, reason, failed_at) do
    update_telephony_claim(agent, claim, fn current ->
      case current.call do
        %{state: :admitting} = call ->
          {:ok,
           %{
             current
             | call: %{
                 call
                 | state: :failed,
                   terminal_reason: reason,
                   ended_at: failed_at
               }
           }}

        %{state: :failed, terminal_reason: ^reason} ->
          {:ok, current}

        _call ->
          {:error, :call_unavailable}
      end
    end)
  end

  def issue_join_token(agent, tenant_key, call_id, participant_key, token) do
    Agent.get_and_update(agent, fn state ->
      with {:ok, call} <- Map.fetch(state.calls, {tenant_key, call_id}),
           {:ok, participant_ref} <- Map.fetch(call.participant_routes, participant_key),
           :ok <- token_binding(token, tenant_key, call_id, participant_key, participant_ref),
           :ok <- admission_available(state, call, participant_ref),
           false <- Map.has_key?(state.tokens, token.digest) do
        {{:ok, token}, %{state | tokens: Map.put(state.tokens, token.digest, token)}}
      else
        :error -> {{:error, :not_found}, state}
        true -> {{:error, :join_token_conflict}, state}
        {:error, _reason} = error -> {error, state}
      end
    end)
  end

  def claim_join_token(agent, digest, expected_scope, now) do
    Agent.get_and_update(agent, fn state ->
      with {:ok, token} <- Map.fetch(state.tokens, digest),
           :ok <- expected_scope(token, expected_scope),
           :ok <- token_available(token, now),
           {:ok, call} <- Map.fetch(state.calls, {token.tenant_key, token.call_id}),
           :ok <- admission_available(state, call, token.participant_ref) do
        consumed = %{token | consumed_at: now}
        call = if call.state == :prepared, do: %{call | state: :admitting}, else: call
        participant = Map.fetch!(call.plan.participants, token.participant_ref)

        claim = %Vxpipe.Calls.AdmissionClaim{
          call: call,
          token_id: token.id,
          participant_key: token.participant_key,
          participant_ref: token.participant_ref,
          participant_id: participant.participant_id,
          accepted_at: now
        }

        admission = %{
          call_id: call.id,
          participant_ref: token.participant_ref,
          participant_key: token.participant_key,
          token_id: token.id,
          accepted_at: now,
          released_at: nil
        }

        next_state = %{
          state
          | calls: Map.put(state.calls, {call.tenant_key, call.id}, call),
            tokens: Map.put(state.tokens, digest, consumed),
            admissions:
              Map.put(state.admissions, {call.id, token.participant_ref, token.id}, admission)
        }

        {{:ok, claim}, next_state}
      else
        :error -> {{:error, :token_not_found}, state}
        {:error, _reason} = error -> {error, state}
      end
    end)
  end

  def release_admission(agent, claim, released_at) do
    Agent.get_and_update(agent, fn state ->
      key = {claim.call.id, claim.participant_ref, claim.token_id}

      with {:ok, _call} <- Map.fetch(state.calls, {claim.call.tenant_key, claim.call.id}),
           {:ok, admission} <- Map.fetch(state.admissions, key),
           true <- admission.participant_key == claim.participant_key do
        admission = %{admission | released_at: admission.released_at || released_at}
        {:ok, %{state | admissions: Map.put(state.admissions, key, admission)}}
      else
        _missing -> {{:error, :admission_not_found}, state}
      end
    end)
  end

  def admissions(agent), do: Agent.get(agent, &Map.values(&1.admissions))

  def mark_call_started(agent, claim, incarnation_id, started_at) do
    Agent.get_and_update(agent, fn state ->
      with {:ok, call} <- Map.fetch(state.calls, {claim.call.tenant_key, claim.call.id}),
           :ok <- matching_admission(state, claim),
           {:ok, updated} <- start_call(call, incarnation_id, started_at) do
        {{:ok, updated},
         %{state | calls: Map.put(state.calls, {updated.tenant_key, updated.id}, updated)}}
      else
        :error -> {{:error, :not_found}, state}
        {:error, _reason} = error -> {error, state}
      end
    end)
  end

  def mark_call_failed(agent, claim, reason, failed_at) do
    Agent.get_and_update(agent, fn state ->
      with {:ok, call} <- Map.fetch(state.calls, {claim.call.tenant_key, claim.call.id}),
           :ok <- matching_admission(state, claim),
           {:ok, updated} <- fail_call(call, reason, failed_at) do
        {{:ok, updated},
         %{state | calls: Map.put(state.calls, {updated.tenant_key, updated.id}, updated)}}
      else
        :error -> {{:error, :not_found}, state}
        {:error, _reason} = error -> {error, state}
      end
    end)
  end

  defp routes_for(state, tenant_key, flow_id, revision_number) do
    state.routes
    |> Map.values()
    |> Enum.filter(fn route ->
      route.tenant_key == tenant_key and route.flow_id == flow_id and
        route.flow_revision == revision_number
    end)
    |> Enum.sort_by(& &1.participant_ref)
  end

  defp telephony_routes_for(state, tenant_key, flow_id, revision_number) do
    state.telephony_routes
    |> Enum.filter(fn route ->
      route.tenant_key == tenant_key and route.flow_id == flow_id and
        route.flow_revision == revision_number
    end)
    |> Enum.sort_by(& &1.participant_ref)
  end

  defp match_scope?(route, {:tenant, tenant_key}), do: route.tenant_key == tenant_key

  defp token_binding(token, tenant_key, call_id, participant_key, participant_ref) do
    if token.tenant_key == tenant_key and token.call_id == call_id and
         token.participant_key == participant_key and token.participant_ref == participant_ref,
       do: :ok,
       else: {:error, :token_scope_mismatch}
  end

  defp insert_incoming_claim(state, event_key, leg_key, claim) do
    call_key = {claim.call.tenant_key, claim.call.id}

    if Map.has_key?(state.calls, call_key) do
      {{:error, :call_id_conflict}, state}
    else
      next_state = %{
        state
        | calls: Map.put(state.calls, call_key, claim.call),
          telephony_event_claims: Map.put(state.telephony_event_claims, event_key, claim),
          telephony_leg_claims: Map.put(state.telephony_leg_claims, leg_key, claim)
      }

      {{:ok, claim}, next_state}
    end
  end

  defp current_claim(state, claim) do
    call = Map.fetch!(state.calls, {claim.call.tenant_key, claim.call.id})
    %{claim | call: call}
  end

  defp update_telephony_claim(agent, claim, transition) do
    if TelephonyAdmissionClaim.valid_service?(claim),
      do: transition_telephony_claim(agent, claim, transition),
      else: {:error, :telephony_service_mismatch}
  end

  defp transition_telephony_claim(agent, claim, transition) do
    Agent.get_and_update(agent, fn state ->
      event_key =
        {claim.call.tenant_key, claim.service_id, claim.provider, claim.provider_event_id}

      leg_key =
        {claim.call.tenant_key, claim.service_id, claim.provider, claim.provider_call_leg_id}

      with {:ok, current} <- Map.fetch(state.telephony_event_claims, event_key),
           {:ok, leg_claim} <- Map.fetch(state.telephony_leg_claims, leg_key),
           true <- TelephonyAdmissionClaim.same_leg?(current, claim),
           true <- current.call.id == claim.call.id and leg_claim.call.id == claim.call.id,
           {:ok, updated} <- transition.(current) do
        call_key = {updated.call.tenant_key, updated.call.id}

        next_state = %{
          state
          | calls: Map.put(state.calls, call_key, updated.call),
            telephony_event_claims: Map.put(state.telephony_event_claims, event_key, updated),
            telephony_leg_claims: Map.put(state.telephony_leg_claims, leg_key, updated)
        }

        {{:ok, updated}, next_state}
      else
        {:error, reason} -> {{:error, reason}, state}
        _missing_or_mismatched -> {{:error, :telephony_leg_not_found}, state}
      end
    end)
  end

  defp expected_scope(token, expected_scope) do
    if token.tenant_key == expected_scope.tenant_key and token.call_id == expected_scope.call_id and
         token.participant_key == expected_scope.participant_key,
       do: :ok,
       else: {:error, :token_scope_mismatch}
  end

  defp token_available(%{consumed_at: %DateTime{}}, _now),
    do: {:error, :token_already_claimed}

  defp token_available(token, now) do
    if DateTime.compare(now, token.expires_at) == :lt,
      do: :ok,
      else: {:error, :token_expired}
  end

  defp admission_available(state, call, participant_ref) do
    cond do
      call.state in [:ended, :failed] ->
        {:error, :call_unavailable}

      Enum.any?(state.admissions, fn {_key, admission} ->
        admission.call_id == call.id and admission.participant_ref == participant_ref and
            is_nil(admission.released_at)
      end) ->
        {:error, :participant_admission_unavailable}

      call.state == :prepared and participant_ref != call.entry_caller ->
        {:error, :participant_admission_unavailable}

      call.state == :admitting ->
        {:error, :participant_admission_pending}

      true ->
        :ok
    end
  end

  defp matching_admission(state, claim) do
    case Map.fetch(state.admissions, {claim.call.id, claim.participant_ref, claim.token_id}) do
      {:ok, %{token_id: token_id}} when token_id == claim.token_id -> :ok
      _missing_or_other -> {:error, :admission_not_found}
    end
  end

  defp start_call(%{state: :admitting} = call, incarnation_id, started_at) do
    {:ok,
     %{
       call
       | state: :running,
         incarnation_id: incarnation_id,
         started_at: started_at,
         terminal_reason: nil
     }}
  end

  defp start_call(%{state: :running} = call, _incarnation_id, _started_at), do: {:ok, call}
  defp start_call(_call, _incarnation_id, _started_at), do: {:error, :call_unavailable}

  defp fail_call(%{state: :admitting} = call, reason, failed_at) do
    {:ok, %{call | state: :failed, terminal_reason: reason, ended_at: failed_at}}
  end

  defp fail_call(%{state: :failed} = call, _reason, _failed_at), do: {:ok, call}
  defp fail_call(_call, _reason, _failed_at), do: {:error, :call_unavailable}
end
