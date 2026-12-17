defmodule Vxpipe.Persistence.TelephonyCallStore do
  @moduledoc false

  import Ecto.Query

  alias Vxpipe.Persistence.FlowId
  alias Ecto.Multi
  alias Vxpipe.Calls.TelephonyAdmissionClaim
  alias Vxpipe.Persistence.PreparedCallRecord
  alias Vxpipe.Persistence.Schema.{Flow, Tenant}
  alias Vxpipe.Persistence.Schema.FlowRevision, as: StoredRevision
  alias Vxpipe.Persistence.Schema.TelephonyLeg, as: StoredTelephonyLeg

  @spec claim(module(), TelephonyAdmissionClaim.t(), (-> {:ok, :authorized} | {:error, term()})) ::
          {:ok, TelephonyAdmissionClaim.t()}
          | {:duplicate, TelephonyAdmissionClaim.t()}
          | {:error, term()}
  def claim(repo, %TelephonyAdmissionClaim{} = claim, authorize) when is_function(authorize, 0) do
    if TelephonyAdmissionClaim.valid_service?(claim) do
      case existing_claim(repo, claim) do
        :none -> insert_claim(repo, claim, authorize)
        result -> result
      end
    else
      {:error, :telephony_service_mismatch}
    end
  end

  @spec mark_started(module(), TelephonyAdmissionClaim.t(), String.t(), DateTime.t()) ::
          {:ok, TelephonyAdmissionClaim.t()} | {:error, term()}
  def mark_started(repo, %TelephonyAdmissionClaim{} = claim, incarnation_id, started_at) do
    project_lifecycle(repo, claim, fn repo, call, leg ->
      with :ok <- Vxpipe.Persistence.CallIncarnationBinding.allow_start(call, incarnation_id),
           {:ok, call} <-
             Vxpipe.Persistence.CallIncarnationBinding.bind(repo, call, incarnation_id),
           {:ok, call} <- start_call(repo, call, incarnation_id, started_at),
           {:ok, _leg} <- activate_leg(repo, leg, incarnation_id) do
        {:ok, call}
      else
        {:error, :call_incarnation_mismatch} -> {:error, :call_unavailable}
        {:error, _reason} = error -> error
      end
    end)
  end

  @spec mark_failed(module(), TelephonyAdmissionClaim.t(), atom(), DateTime.t()) ::
          {:ok, TelephonyAdmissionClaim.t()} | {:error, term()}
  def mark_failed(repo, %TelephonyAdmissionClaim{} = claim, reason, failed_at) do
    project_lifecycle(repo, claim, fn repo, call, leg ->
      with {:ok, call} <- fail_call(repo, call, reason, failed_at),
           {:ok, _leg} <- end_leg(repo, leg) do
        {:ok, call}
      end
    end)
  end

  def expire_caller_recoveries(repo, now, limit) do
    timestamp = DateTime.to_iso8601(now)

    query =
      from(leg in StoredTelephonyLeg,
        join: call in assoc(leg, :call),
        where: leg.incarnation_id == call.incarnation_id and call.incarnation_binding_verified,
        where:
          fragment(
            "? <> '{}'::jsonb AND NOT jsonb_exists(?, 'carrier_unknown') AND NOT jsonb_exists(?, 'carrier_ended') AND NOT jsonb_exists(?, 'transfer_bridged')",
            leg.recovery,
            leg.recovery,
            leg.recovery,
            leg.recovery
          ),
        where:
          fragment(
            "COALESCE(? #>> '{announcement_requested,deadline}', ? #>> '{transfer_announcement_requested,deadline}')::timestamptz <= ?::timestamptz",
            leg.recovery,
            leg.recovery,
            type(^timestamp, :string)
          ),
        order_by: leg.id,
        limit: ^limit,
        lock: fragment("FOR UPDATE OF ? SKIP LOCKED", leg)
      )

    repo.transaction(fn ->
      legs = repo.all(query)

      Enum.each(legs, fn leg ->
        {id, deadline} = termination_intent(leg.recovery)
        evidence = %{"recorded_at" => timestamp, "deadline" => deadline, "command_id" => id}

        repo.update!(
          Ecto.Changeset.change(leg, recovery: Map.put(leg.recovery, "carrier_unknown", evidence))
        )
      end)

      length(legs)
    end)
  end

  def find_caller_recovery(repo, scope, event) do
    query =
      from(leg in StoredTelephonyLeg,
        join: call in assoc(leg, :call),
        join: tenant in assoc(call, :tenant),
        join: revision in assoc(call, :flow_revision),
        join: flow in assoc(revision, :flow),
        where:
          leg.provider == "telnyx" and leg.tenant_id == tenant.id and
            leg.provider_connection_id == ^event.provider_connection_id and
            leg.provider_call_control_id == ^event.provider_call_control_id and
            leg.provider_call_leg_id == ^event.provider_call_leg_id and
            leg.provider_call_session_id == ^event.provider_call_session_id and
            leg.incarnation_id == call.incarnation_id and call.incarnation_binding_verified,
        select: {leg, call, {tenant, flow, revision}}
      )

    with {leg, call, {tenant, _, _} = selection} <- repo.one(query),
         true <- scope in [:platform, {:tenant, tenant.key}],
         {id, deadline} <- termination_intent(leg.recovery),
         {:ok, expiry, 0} <- DateTime.from_iso8601(deadline),
         %TelephonyAdmissionClaim{} = claim <- to_claim(leg, call, selection) do
      {:ok, claim, id, expiry}
    else
      _unmatched -> {:error, :not_found}
    end
  end

  defp termination_intent(%{
         "announcement_requested" => %{"command_id" => "recovery-" <> leg, "deadline" => deadline}
       }),
       do: {"hangup-" <> leg, deadline}

  defp termination_intent(%{
         "transfer_announcement_requested" => %{
           "command_id" => "recovery-transfer-" <> leg,
           "deadline" => deadline
         }
       }),
       do: {"hangup-" <> leg, deadline}

  defp termination_intent(_evidence), do: nil

  def record_caller_recovery(repo, claim, entry, command_id, deadline) do
    {phase, details} = recovery_details(entry)

    result =
      project_lifecycle(repo, claim, fn repo, call, leg ->
        if leg.incarnation_id == claim.call.incarnation_id and call.incarnation_binding_verified and
             call.room_id == claim.call.room_id and call.incarnation_id == leg.incarnation_id do
          record = %{
            "command_id" => command_id,
            "deadline" => DateTime.to_iso8601(deadline),
            "recorded_at" => DateTime.to_iso8601(DateTime.utc_now())
          }

          evidence = Map.put_new(leg.recovery, Atom.to_string(phase), Map.merge(record, details))
          state = if phase == :carrier_ended, do: "ended", else: leg.state

          with {:ok, _leg} <-
                 repo.update(Ecto.Changeset.change(leg, recovery: evidence, state: state)) do
            {:ok, call}
          end
        else
          {:error, :call_incarnation_mismatch}
        end
      end)

    case result do
      {:ok, _claim} -> :ok
      error -> error
    end
  end

  defp recovery_details({:timed, entry, elapsed_ms}) do
    {phase, details} = recovery_details(entry)
    {phase, Map.put(details, "elapsed_ms", elapsed_ms)}
  end

  defp recovery_details({phase, reason}), do: {phase, %{"reason" => Atom.to_string(reason)}}
  defp recovery_details(phase), do: {phase, %{}}

  defp insert_claim(repo, claim, authorize) do
    call = claim.call

    multi =
      Multi.new()
      |> Multi.run(:selection, fn repo, _changes ->
        fetch_selection(repo, call.tenant_key, call.flow_id, call.flow_revision)
      end)
      |> Multi.run(:credentials, fn _repo, _changes -> authorize.() end)
      |> Multi.run(:display, fn repo, _changes -> account_display(repo, claim) end)
      |> Multi.insert(:call, fn %{selection: {tenant, _flow, revision}, display: display} ->
        call
        |> PreparedCallRecord.changeset(tenant, revision)
        |> Ecto.Changeset.change(display)
      end)
      |> Multi.insert(:telephony_leg, fn %{
                                           selection: {tenant, _flow, _revision},
                                           call: stored_call
                                         } ->
        leg_changeset(claim, tenant, stored_call)
      end)

    case repo.transaction(multi) do
      {:ok, %{call: stored_call, selection: selection}} ->
        with {:ok, loaded_call} <- PreparedCallRecord.load(stored_call, selection) do
          {:ok, %{claim | call: loaded_call}}
        end

      {:error, :call, changeset, _changes} ->
        if unique_error?(changeset),
          do: {:error, :call_id_conflict},
          else: {:error, :call_insert_failed}

      {:error, :telephony_leg, changeset, _changes} ->
        if unique_error?(changeset),
          do: existing_after_conflict(repo, claim),
          else: {:error, :telephony_leg_insert_failed}

      {:error, _operation, reason, _changes} ->
        {:error, reason}
    end
  end

  # The credential check holds the account lock until this transaction commits.
  defp account_display(repo, %{provider: :asterisk, call: call, service_id: id}) do
    with {:ok, account} <- Vxpipe.Persistence.SIPAccountStore.fetch(repo, call.tenant_key, id) do
      {:ok,
       %{
         incoming_to: account.extension || id,
         local_account_name: account.name,
         local_extension: account.extension
       }}
    end
  end

  defp account_display(_repo, _claim), do: {:ok, %{}}

  defp fetch_selection(repo, tenant_key, flow_id, revision_number) do
    query =
      from(revision in StoredRevision,
        join: flow in Flow,
        on: flow.id == revision.flow_id,
        join: tenant in Tenant,
        on: tenant.id == flow.tenant_id,
        where:
          tenant.key == ^tenant_key and flow.id == ^FlowId.database_id(flow_id) and
            revision.revision == ^revision_number,
        select: {tenant, flow, revision}
      )

    case repo.one(query) do
      nil -> {:error, :flow_revision_not_found}
      selection -> {:ok, selection}
    end
  end

  defp leg_changeset(claim, tenant, call) do
    StoredTelephonyLeg.changeset(%StoredTelephonyLeg{}, %{
      tenant_id: tenant.id,
      call_id: call.id,
      provider: Atom.to_string(claim.provider),
      connection_type: claim.connection_type,
      remote_attempt_id: claim.remote_attempt_id,
      service: claim.service,
      service_id: claim.service_id,
      provider_event_id: claim.provider_event_id,
      provider_connection_id: claim.provider_connection_id,
      provider_call_control_id: claim.provider_call_control_id,
      provider_call_leg_id: claim.provider_call_leg_id,
      provider_call_session_id: claim.provider_call_session_id,
      participant_ref: claim.participant_ref,
      participant_id: claim.participant_id,
      state: "admitting",
      accepted_at: claim.accepted_at
    })
  end

  defp existing_claim(repo, %{remote_attempt_id: id} = claim) when is_binary(id) do
    case fetch_claim(repo, claim, :remote_attempt_id, id) do
      nil -> :none
      existing -> duplicate_outcome(existing, claim)
    end
  end

  defp existing_claim(repo, claim) do
    event_claim =
      fetch_claim(
        repo,
        claim,
        :provider_event_id,
        claim.provider_event_id
      )

    leg_claim =
      fetch_claim(
        repo,
        claim,
        :provider_call_leg_id,
        claim.provider_call_leg_id
      )

    case existing_outcome(event_claim, leg_claim, claim) do
      :none -> historical_collision(repo, claim)
      result -> result
    end
  end

  defp existing_after_conflict(repo, claim) do
    case existing_claim(repo, claim) do
      :none -> {:error, :telephony_leg_conflict}
      result -> result
    end
  end

  defp existing_outcome(nil, nil, _claim), do: :none

  defp existing_outcome(%TelephonyAdmissionClaim{} = existing, _leg, claim),
    do: duplicate_outcome(existing, claim)

  defp existing_outcome(nil, %TelephonyAdmissionClaim{} = existing, claim),
    do: duplicate_outcome(existing, claim)

  defp duplicate_outcome(existing, claim) do
    if TelephonyAdmissionClaim.same_leg?(existing, claim),
      do: {:duplicate, existing},
      else: {:error, :telephony_leg_conflict}
  end

  defp fetch_claim(repo, claim, field_name, value) do
    query =
      from(leg in StoredTelephonyLeg,
        join: call in assoc(leg, :call),
        join: tenant in assoc(call, :tenant),
        join: revision in assoc(call, :flow_revision),
        join: flow in assoc(revision, :flow),
        where:
          leg.provider == ^Atom.to_string(claim.provider) and field(leg, ^field_name) == ^value,
        select: {leg, call, {tenant, flow, revision}}
      )

    query =
      if claim.provider == :telnyx and is_nil(claim.connection_type) do
        from(leg in query, where: leg.provider_connection_id == ^claim.provider_connection_id)
      else
        from([leg, _call, tenant] in query,
          where:
            tenant.key == ^claim.call.tenant_key and leg.tenant_id == tenant.id and
              leg.service_id == ^claim.service_id
        )
      end

    query =
      if claim.connection_type,
        do: from(leg in query, where: leg.connection_type == ^claim.connection_type),
        else: query

    case repo.one(query) do
      nil -> nil
      {leg, call, selection} -> to_claim(leg, call, selection)
    end
  end

  defp historical_collision(repo, claim) do
    query =
      from(leg in StoredTelephonyLeg,
        join: tenant in assoc(leg, :tenant),
        where:
          tenant.key == ^claim.call.tenant_key and is_nil(leg.service_id) and
            leg.provider == ^Atom.to_string(claim.provider) and
            leg.provider_connection_id == ^claim.provider_connection_id and
            (leg.provider_event_id == ^claim.provider_event_id or
               leg.provider_call_leg_id == ^claim.provider_call_leg_id),
        select: 1,
        limit: 1
      )

    case repo.one(query) do
      nil -> :none
      1 -> {:error, :legacy_telephony_claim}
    end
  end

  defp project_lifecycle(repo, claim, transition) do
    if TelephonyAdmissionClaim.valid_service?(claim),
      do: transition_claim(repo, claim, transition),
      else: {:error, :telephony_service_mismatch}
  end

  defp transition_claim(repo, claim, transition) do
    repo.transaction(fn ->
      with {leg, call, selection} <- fetch_stored_claim(repo, claim),
           :ok <- matching_claim(leg, call, selection, claim),
           {:ok, call} <- transition.(repo, call, leg),
           {:ok, prepared_call} <- PreparedCallRecord.load(call, selection) do
        %{claim | call: prepared_call}
      else
        nil -> repo.rollback(:telephony_leg_not_found)
        {:error, %Ecto.Changeset{}} -> repo.rollback(:telephony_lifecycle_projection_failed)
        {:error, reason} -> repo.rollback(reason)
      end
    end)
  end

  defp fetch_stored_claim(repo, claim) do
    query =
      from(leg in StoredTelephonyLeg,
        join: call in assoc(leg, :call),
        join: tenant in assoc(call, :tenant),
        join: revision in assoc(call, :flow_revision),
        join: flow in assoc(revision, :flow),
        where:
          tenant.key == ^claim.call.tenant_key and leg.tenant_id == tenant.id and
            leg.service_id == ^claim.service_id and
            leg.provider == ^Atom.to_string(claim.provider) and
            leg.service == ^claim.service,
        lock: "FOR UPDATE",
        select: {leg, call, {tenant, flow, revision}}
      )

    repo.one(Vxpipe.Persistence.TelephonyLegQuery.for_claim(query, claim))
  end

  defp matching_claim(leg, call, {tenant, _flow, _revision}, claim) do
    if leg.provider_event_id == claim.provider_event_id and
         leg.provider_connection_id == claim.provider_connection_id and
         leg.provider_call_control_id == claim.provider_call_control_id and
         leg.provider_call_session_id == claim.provider_call_session_id and
         leg.participant_ref == claim.participant_ref and
         leg.participant_id == claim.participant_id and
         call.public_id == claim.call.id and tenant.key == claim.call.tenant_key,
       do: :ok,
       else: {:error, :telephony_leg_conflict}
  end

  defp start_call(repo, %{state: :admitting} = call, incarnation_id, started_at) do
    repo.update(Vxpipe.Persistence.Schema.Call.start_changeset(call, incarnation_id, started_at))
  end

  defp start_call(
         _repo,
         %{state: :running, incarnation_id: incarnation_id} = call,
         incarnation_id,
         _at
       ),
       do: {:ok, call}

  defp start_call(_repo, _call, _incarnation_id, _started_at),
    do: {:error, :call_unavailable}

  defp fail_call(repo, %{state: :admitting} = call, reason, failed_at) do
    repo.update(Vxpipe.Persistence.Schema.Call.failure_changeset(call, reason, failed_at))
  end

  defp fail_call(_repo, %{state: :failed, terminal_reason: reason} = call, reason, _failed_at),
    do: {:ok, call}

  defp fail_call(_repo, _call, _reason, _failed_at), do: {:error, :call_unavailable}

  defp activate_leg(repo, %{state: "admitting"} = leg, incarnation_id) do
    repo.update(StoredTelephonyLeg.activate_changeset(leg, incarnation_id))
  end

  defp activate_leg(
         _repo,
         %{state: "active", incarnation_id: incarnation_id} = leg,
         incarnation_id
       ),
       do: {:ok, leg}

  defp activate_leg(_repo, _leg, _incarnation_id), do: {:error, :telephony_leg_unavailable}

  defp end_leg(repo, %{state: "admitting"} = leg) do
    repo.update(StoredTelephonyLeg.end_changeset(leg))
  end

  defp end_leg(_repo, %{state: "ended"} = leg), do: {:ok, leg}
  defp end_leg(_repo, _leg), do: {:error, :telephony_leg_unavailable}

  defp to_claim(leg, call, selection) do
    case PreparedCallRecord.load(call, selection) do
      {:ok, prepared_call} ->
        %TelephonyAdmissionClaim{
          call: prepared_call,
          participant_ref: leg.participant_ref,
          participant_id: leg.participant_id,
          provider: stored_provider(leg.provider),
          connection_type: leg.connection_type,
          remote_attempt_id: leg.remote_attempt_id,
          service: leg.service,
          service_id: leg.service_id,
          provider_event_id: leg.provider_event_id,
          provider_connection_id: leg.provider_connection_id,
          provider_call_control_id: leg.provider_call_control_id,
          provider_call_leg_id: leg.provider_call_leg_id,
          provider_call_session_id: leg.provider_call_session_id,
          accepted_at: leg.accepted_at
        }

      {:error, _reason} ->
        nil
    end
  end

  defp stored_provider("asterisk"), do: :asterisk
  defp stored_provider("telnyx"), do: :telnyx
  defp stored_provider("twilio"), do: :twilio

  defp unique_error?(changeset) do
    Enum.any?(changeset.errors, fn {_field, {_message, metadata}} ->
      metadata[:constraint] == :unique
    end)
  end
end
