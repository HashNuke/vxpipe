defmodule Vxpipe.Persistence.AdminStore do
  @moduledoc "Ecto adapter for installation-operator read workflows."

  @behaviour Vxpipe.Calls.AdminRepository

  import Ecto.Query

  alias Vxpipe.Persistence.FlowId
  alias Vxpipe.Calls.{CallDirectorySummary, FlowFilter, FlowSummary}
  alias Vxpipe.Calls.ProviderCredential, as: DomainProviderCredential
  alias Vxpipe.Calls.TelephonyService, as: DomainTelephonyService
  alias Vxpipe.Calls.Tenant, as: DomainTenant

  alias Vxpipe.Persistence.Schema.{
    Call,
    Flow,
    CallDetailsPublication,
    FlowRevision,
    ProviderCredential,
    TelephonyService,
    Tenant
  }

  @flow_filter_limit 100
  @service_inventory_limit 100

  @compiled_direction_sql "?->>'direction'"
  @compiled_service_sql "? #>> ARRAY['participants', ?->>'entry_caller', 'connection', 'service']"

  @impl true
  defdelegate search_tenants(repo, scope, query, limit, offset),
    to: Vxpipe.Persistence.TenantDirectoryStore,
    as: :search

  @impl true
  defdelegate tenant_candidates(repo, scope, limit),
    to: Vxpipe.Persistence.TenantDirectoryStore,
    as: :candidates

  @impl true
  def list_tenants(repo, limit, offset),
    do: Vxpipe.Persistence.TenantDirectoryStore.list(repo, :all, limit, offset)

  @impl true
  defdelegate list_tenants_scoped(repo, scope, limit, offset),
    to: Vxpipe.Persistence.TenantDirectoryStore,
    as: :list

  @impl true
  def list_flows(repo, tenant_key, limit, offset) do
    latest_numbers =
      from(revision in FlowRevision,
        group_by: revision.flow_id,
        select: %{
          flow_id: revision.flow_id,
          revision: max(revision.revision)
        }
      )

    call_counts =
      from(call in Call,
        join: revision in FlowRevision,
        on: revision.id == call.flow_revision_id,
        group_by: revision.flow_id,
        select: %{flow_id: revision.flow_id, value: count(call.id)}
      )

    flow_page =
      from(flow in Flow,
        join: tenant in Tenant,
        on: tenant.id == flow.tenant_id,
        join: latest_number in subquery(latest_numbers),
        on: latest_number.flow_id == flow.id,
        join: latest in FlowRevision,
        on:
          latest.flow_id == flow.id and
            latest.revision == latest_number.revision,
        left_join: published in FlowRevision,
        on: published.id == flow.published_revision_id,
        left_join: calls in subquery(call_counts),
        on: calls.flow_id == flow.id,
        where: tenant.key == ^tenant_key,
        order_by: [desc: latest.inserted_at, desc: flow.id],
        limit: ^limit,
        offset: ^offset,
        select: %{
          tenant_id: flow.tenant_id,
          id: type(flow.id, :string),
          name: fragment("?->>'name'", latest.flow_definition),
          latest_revision: latest.revision,
          published_revision: published.revision,
          published_version: flow.published_version,
          unpublished_changes: fragment("? IS DISTINCT FROM ?", latest.flow_definition, published.flow_definition),
          call_count: coalesce(calls.value, 0),
          updated_at: latest.inserted_at
        }
      )

    totals =
      from(flow in Flow,
        group_by: flow.tenant_id,
        select: %{tenant_id: flow.tenant_id, value: count(flow.id)}
      )

    query =
      from(tenant in Tenant,
        left_join: total in subquery(totals),
        on: total.tenant_id == tenant.id,
        left_join: flow in subquery(flow_page),
        on: flow.tenant_id == tenant.id,
        where: tenant.key == ^tenant_key,
        order_by: [desc: flow.updated_at, desc: flow.id],
        select: {
          tenant.key,
          tenant.name,
          tenant.timezone,
          tenant.inserted_at,
          flow.id,
          flow.name,
          flow.latest_revision,
          flow.published_revision,
          flow.published_version,
          flow.unpublished_changes,
          flow.call_count,
          flow.updated_at,
          coalesce(total.value, 0)
        }
      )

    repository_result(fn ->
      query
      |> repo.all()
      |> flow_page()
    end)
  end

  @impl true
  def list_calls(repo, tenant_key, flow_id, limit, offset) do
    repository_result(fn ->
      with {:ok, {tenant, tenant_id}} <- fetch_tenant(repo, tenant_key),
           {:ok, {flows, flows_truncated}} <-
             filter_flows(repo, tenant_id, flow_id),
           {:ok, {calls, total}} <-
             call_page(repo, tenant_id, flow_id, limit, offset) do
        {:ok, {tenant, flows, flows_truncated, calls, total}}
      end
    end)
  end

  @impl true
  def recent_calls(repo, tenant_key, limit) do
    repository_result(fn ->
      case fetch_tenant(repo, tenant_key) do
        {:error, :tenant_not_found} ->
          {:ok, []}

        {:ok, {_tenant, tenant_id}} ->
          rows =
            tenant_id
            |> directory_base()
            |> directory_select()
            |> directory_order()
            |> limit(^limit)
            |> repo.all()

          {:ok, Enum.map(rows, &call_summary/1)}
      end
    end)
  end

  @impl true
  def fetch_call_context(repo, tenant_key, call_id) do
    repository_result(fn ->
      with {:ok, {tenant, tenant_id}} <- fetch_tenant(repo, tenant_key) do
        query =
          tenant_id
          |> directory_base()
          |> where([call, _revision, _flow, _publication], call.public_id == ^call_id)
          |> directory_select()

        case repo.one(query) do
          nil -> {:error, :call_not_found}
          row -> {:ok, {tenant, call_summary(row)}}
        end
      end
    end)
  end

  @impl true
  def list_telephony_applications(repo, tenant_key) do
    repository_result(fn ->
      with {:ok, {tenant, tenant_id}} <- fetch_tenant(repo, tenant_key) do
        services =
          repo.all(
            from(s in TelephonyService,
              where:
                s.tenant_id == ^tenant_id and s.provider == "telnyx" and
                  s.credential_name == "telnyx",
              order_by: [asc: s.name],
              limit: 101
            )
          )

        {visible, extra} = Enum.split(services, 100)
        names = Enum.map(visible, & &1.name)

        {tenant_override?, platform_available?} = scoped_telnyx_ownership(repo, tenant_id)

        routes =
          repo.all(
            from(r in Vxpipe.Persistence.Schema.TelephonyRoute,
              join: revision in assoc(r, :flow_revision),
              join: flow in assoc(revision, :flow),
              where:
                r.tenant_id == ^tenant_id and flow.tenant_id == ^tenant_id and r.service in ^names and
                  not is_nil(r.published_at) and flow.published_revision_id == revision.id,
              order_by: [
                asc: r.service,
                asc: r.number,
                asc: flow.id,
                asc: r.participant_ref
              ],
              limit: 501,
              select: %{
                tenant_key: ^tenant_key,
                service: r.service,
                number: r.number,
                flow_id: type(flow.id, :string),
                flow_name: fragment("?->>'name'", revision.flow_definition),
                flow_revision: revision.revision,
                participant_ref: r.participant_ref,
                ambiguous: fragment("count(*) OVER (PARTITION BY ?, ?) > 1", r.service, r.number)
              }
            )
          )

        {visible_routes, extra_routes} = Enum.split(routes, 500)

        {:ok,
         {tenant,
          Enum.map(
            visible,
            &telephony_metadata(&1, tenant.key, tenant_override?, platform_available?)
          ), visible_routes, extra != [] or extra_routes != []}}
      end
    end)
  end

  @impl true
  def list_services(repo, tenant_key) do
    repository_result(fn ->
      with {:ok, {tenant, tenant_id}} <- fetch_tenant(repo, tenant_key) do
        credentials =
          ProviderCredential
          |> where([credential], credential.tenant_id == ^tenant_id)
          |> order_by([credential], asc: credential.provider, asc: credential.name)
          |> limit(^(@service_inventory_limit + 1))
          |> select(
            [credential],
            struct(credential, [
              :public_id,
              :provider,
              :name,
              :auth_kind,
              :version,
              :payload_schema_version,
              :status,
              :secret_hints,
              :last_validated_at,
              :encryption_key_id,
              :inserted_at,
              :updated_at
            ])
          )
          |> repo.all()
          |> Enum.map(&credential_metadata(&1, tenant.key))

        {visible_credentials, remaining_credentials} =
          Enum.split(credentials, @service_inventory_limit)

        visible_credential_ids = Enum.map(visible_credentials, & &1.id)

        {tenant_override?, platform_available?} =
          scoped_telnyx_ownership(repo, tenant_id)

        services =
          TelephonyService
          |> where(
            [service],
            service.tenant_id == ^tenant_id and
              (is_nil(service.connection_type) or service.connection_type != "sip") and
              (service.credential_id in ^visible_credential_ids or
                 is_nil(service.credential_id))
          )
          |> order_by([service], asc: service.provider, asc: service.name)
          |> limit(^(@service_inventory_limit + 1))
          |> select(
            [service],
            struct(service, [
              :public_id,
              :name,
              :ingress_key,
              :provider,
              :provider_connection_id,
              :credential_id,
              :credential_name,
              :public_key,
              :outbound_number,
              :answering_machine_detection,
              :media_token_ttl_ms,
              :webhook_tolerance_seconds,
              :inserted_at,
              :updated_at
            ])
          )
          |> repo.all()
          |> Enum.map(&telephony_metadata(&1, tenant.key, tenant_override?, platform_available?))

        {visible_services, remaining_services} = Enum.split(services, @service_inventory_limit)

        {:ok,
         {tenant, visible_credentials, visible_services,
          remaining_credentials != [] or remaining_services != []}}
      end
    end)
  end

  defp flow_page([]), do: {:error, :tenant_not_found}

  defp flow_page([
         {key, tenant_name, tenant_zone, tenant_inserted_at, nil, nil, nil, nil, nil, nil, nil,
          nil, total}
       ]) do
    tenant = %DomainTenant{
      key: key,
      name: tenant_name,
      timezone: tenant_zone,
      inserted_at: tenant_inserted_at
    }

    {:ok, {tenant, [], total}}
  end

  defp flow_page(rows) do
    [{key, tenant_name, tenant_zone, tenant_inserted_at, _, _, _, _, _, _, _, _, total} | _rest] =
      rows

    tenant = %DomainTenant{
      key: key,
      name: tenant_name,
      timezone: tenant_zone,
      inserted_at: tenant_inserted_at
    }

    flows =
      Enum.map(rows, fn {_key, _tenant_name, _tenant_zone, _tenant_inserted_at, id, name,
                         latest_revision, published_revision, published_version,
                         unpublished_changes, call_count, updated_at, ^total} ->
        %FlowSummary{
          id: id,
          name: name,
          latest_revision: latest_revision,
          published_revision: published_revision,
          published_version: published_version,
          unpublished_changes: unpublished_changes,
          call_count: call_count,
          updated_at: updated_at
        }
      end)

    {:ok, {tenant, flows, total}}
  end

  defp fetch_tenant(repo, tenant_key) do
    query =
      from(tenant in Tenant,
        where: tenant.key == ^tenant_key,
        select: {tenant.id, tenant.key, tenant.name, tenant.timezone, tenant.inserted_at}
      )

    case repo.one(query) do
      nil ->
        {:error, :tenant_not_found}

      {id, key, name, timezone, inserted_at} ->
        {:ok,
         {%DomainTenant{key: key, name: name, timezone: timezone, inserted_at: inserted_at}, id}}
    end
  end

  @impl true
  def search_flows(repo, tenant_key, query, limit, offset) do
    repository_result(fn ->
      with {:ok, {_tenant, tenant_id}} <- fetch_tenant(repo, tenant_key) do
        rows =
          flow_choices(tenant_id)
          |> where(
            [flow, _number, latest],
            fragment(
              "strpos(lower(coalesce(?->>'name', '')), lower(?)) > 0",
              latest.flow_definition,
              ^query
            ) or
              fragment("strpos(lower(?), lower(?)) > 0", type(flow.id, :string), ^query)
          )
          |> limit(^(limit + 1))
          |> offset(^offset)
          |> repo.all()

        {visible, rest} = Enum.split(rows, limit)

        {:ok,
         {Enum.map(visible, fn {id, name} -> %FlowFilter{id: id, name: name} end), rest != []}}
      end
    end)
  end

  defp flow_choices(tenant_id) do
    Flow
    |> join(:inner, [flow], latest_number in subquery(latest_revision_numbers()),
      on: latest_number.flow_id == flow.id
    )
    |> join(:inner, [flow, latest_number], latest in FlowRevision,
      on:
        latest.flow_id == flow.id and
          latest.revision == latest_number.revision
    )
    |> where([flow], flow.tenant_id == ^tenant_id)
    |> order_by(
      [flow, _latest_number, latest],
      asc: fragment("lower(?->>'name')", latest.flow_definition),
      asc: flow.id
    )
    |> select(
      [flow, _latest_number, latest],
      {type(flow.id, :string), fragment("?->>'name'", latest.flow_definition)}
    )
  end

  defp filter_flows(repo, tenant_id, selected_id) do
    rows = flow_choices(tenant_id) |> limit(^(@flow_filter_limit + 1)) |> repo.all()

    {visible_rows, remaining_rows} = Enum.split(rows, @flow_filter_limit)

    flows =
      Enum.map(visible_rows, fn {id, name} ->
        %FlowFilter{id: id, name: name}
      end)

    include_selected_flow(
      repo,
      tenant_id,
      flows,
      remaining_rows != [],
      selected_id
    )
  end

  defp include_selected_flow(_repo, _tenant_id, flows, truncated, nil),
    do: {:ok, {flows, truncated}}

  defp include_selected_flow(repo, tenant_id, flows, truncated, selected_id) do
    case Enum.find(flows, &(&1.id == selected_id)) do
      %FlowFilter{} ->
        {:ok, {flows, truncated}}

      nil ->
        query =
          from(flow in Flow,
            join: latest_number in subquery(latest_revision_numbers()),
            on: latest_number.flow_id == flow.id,
            join: latest in FlowRevision,
            on:
              latest.flow_id == flow.id and
                latest.revision == latest_number.revision,
            where:
              flow.tenant_id == ^tenant_id and
                flow.id == ^FlowId.database_id(selected_id),
            select: {type(flow.id, :string), fragment("?->>'name'", latest.flow_definition)}
          )

        case repo.one(query) do
          nil ->
            {:error, :flow_not_found}

          {id, name} ->
            {:ok, {flows ++ [%FlowFilter{id: id, name: name}], truncated}}
        end
    end
  end

  defp call_page(repo, tenant_id, flow_id, limit, offset) do
    base = tenant_id |> directory_base() |> flow_filter(flow_id)

    page_query =
      base
      |> directory_select()
      |> directory_order()
      |> limit(^limit)
      |> offset(^offset)

    total_query =
      from([call, _revision, _flow, _publication] in base,
        select: %{value: count(call.id)}
      )

    query =
      from(total in subquery(total_query),
        left_join: row in subquery(page_query),
        on: true,
        order_by: [desc: row.created_at, desc: row.id],
        select: {row, total.value}
      )

    query
    |> repo.all()
    |> call_rows()
  end

  defp directory_base(tenant_id) do
    from(call in Call,
      join: revision in FlowRevision,
      on: revision.id == call.flow_revision_id,
      join: flow in Flow,
      on: flow.id == revision.flow_id,
      left_join: publication in CallDetailsPublication,
      on: publication.id == call.latest_details_publication_id,
      where: call.tenant_id == ^tenant_id
    )
  end

  defp directory_select(query) do
    from([call, revision, flow, publication] in query,
      select: %{
        id: call.public_id,
        flow_id: type(flow.id, :string),
        flow_name: fragment("?->>'name'", revision.flow_definition),
        flow_revision: revision.revision,
        state: call.state,
        created_at: call.created_at,
        started_at: call.started_at,
        ended_at: call.ended_at,
        terminal_reason: call.terminal_reason,
        archive_state: publication.completeness,
        to_number: call.to_number,
        caller_id_number: call.caller_id_number,
        incoming_from: call.incoming_from,
        local_account_name: call.local_account_name,
        local_extension: call.local_extension,
        revision_direction: fragment(@compiled_direction_sql, revision.compiled_metadata),
        entry_service:
          fragment(@compiled_service_sql, revision.compiled_metadata, revision.compiled_metadata)
      }
    )
  end

  defp directory_order(query) do
    from([call, _revision, _flow, _publication] in query,
      order_by: [desc: call.created_at, desc: call.public_id]
    )
  end

  defp flow_filter(query, nil), do: query

  defp flow_filter(query, flow_id) do
    from([_call, _revision, flow, _publication] in query,
      where: flow.id == ^FlowId.database_id(flow_id)
    )
  end

  defp call_rows([{nil, total}]), do: {:ok, {[], total}}
  defp call_rows([{%{id: nil}, total}]), do: {:ok, {[], total}}

  defp call_rows(rows) do
    {calls, totals} =
      Enum.map_reduce(rows, [], fn {row, total}, totals ->
        {call_summary(row), [total | totals]}
      end)

    case Enum.uniq(totals) do
      [total] -> {:ok, {calls, total}}
      _inconsistent -> {:error, :repository_unavailable}
    end
  end

  defp call_summary(%{
         id: id,
         flow_id: flow_id,
         flow_name: flow_name,
         flow_revision: flow_revision,
         state: state,
         created_at: created_at,
         started_at: started_at,
         ended_at: ended_at,
         terminal_reason: terminal_reason,
         archive_state: archive_state,
         to_number: to_number,
         caller_id_number: caller_id_number,
         incoming_from: incoming_from,
         local_account_name: local_account_name,
         local_extension: local_extension,
         revision_direction: revision_direction,
         entry_service: entry_service
       }) do
    {direction, phone_number} =
      call_direction_phone(
        to_number,
        caller_id_number,
        incoming_from,
        revision_direction,
        entry_service
      )

    %CallDirectorySummary{
      id: id,
      flow_id: flow_id,
      flow_name: flow_name,
      flow_revision: flow_revision,
      state: state,
      created_at: created_at,
      started_at: started_at,
      ended_at: ended_at,
      terminal_reason: terminal_reason,
      archive_state: archive_state || :unconfirmed,
      direction: direction,
      local_account_name: local_account_name,
      local_extension: local_extension,
      phone_number: display_number(direction, phone_number, local_account_name, incoming_from)
    }
  end

  defp display_number(:incoming, nil, name, from) when is_binary(name) do
    if Vxpipe.CallEngine.Telephony.AsteriskAccount.extension?(from), do: from
  end

  defp display_number(_, number, _, _), do: number

  # Remote party is the dialed destination for outgoing calls and the inbound
  # caller for incoming calls. Only validated telephone numbers are shown; SIP
  # and withheld inbound still count as inbound without a number. Rows without
  # call evidence fall back to the pinned revision entry service and direction,
  # otherwise unknown.
  @phone_number ~r/\A\+[1-9][0-9]{1,14}\z/

  defp call_direction_phone(
         to_number,
         caller_id_number,
         incoming_from,
         revision_direction,
         entry_service
       ) do
    cond do
      phone_number?(to_number) -> {:outgoing, to_number}
      present_number?(to_number) -> {:outgoing, nil}
      phone_number?(caller_id_number) -> {:incoming, caller_id_number}
      present_number?(caller_id_number) -> {:incoming, nil}
      phone_number?(incoming_from) -> {:incoming, incoming_from}
      present_number?(incoming_from) -> {:incoming, nil}
      entry_service == "web" -> {:web, nil}
      revision_direction == "outgoing" -> {:outgoing, nil}
      revision_direction == "incoming" -> {:incoming, nil}
      true -> {:unknown, nil}
    end
  end

  defp present_number?(value) when is_binary(value) and byte_size(value) > 0, do: true
  defp present_number?(_value), do: false

  defp phone_number?(value), do: present_number?(value) and Regex.match?(@phone_number, value)

  defp latest_revision_numbers do
    from(revision in FlowRevision,
      group_by: revision.flow_id,
      select: %{
        flow_id: revision.flow_id,
        revision: max(revision.revision)
      }
    )
  end

  defp credential_metadata(stored, tenant_key) do
    %DomainProviderCredential{
      id: stored.public_id,
      tenant_key: tenant_key,
      provider: stored.provider,
      name: stored.name,
      auth_kind: stored.auth_kind,
      version: stored.version,
      payload_schema_version: stored.payload_schema_version,
      status: credential_status(stored.status),
      secret_hints: stored.secret_hints || %{},
      last_validated_at: stored.last_validated_at,
      encryption_key_id: stored.encryption_key_id,
      inserted_at: stored.inserted_at,
      updated_at: stored.updated_at
    }
  end

  # Safe platform service names/ownership for privileged editor lookups.
  #
  # Tenant credentials stay metadata-only (no encrypted payloads, no platform
  # credential rows), so assigned members never receive credentials/secrets.
  # Scoped `telnyx/telnyx` bindings (credential_id nil) resolve their effective
  # owner from storage: tenant override wins, otherwise platform. Legacy
  # credential_id bindings keep `nil` ownership to preserve existing validation.
  # Callers project only `{key, name, provider}` for editor output, stripping
  # ingress keys, credential ids and public keys.
  defp telephony_metadata(stored, tenant_key, tenant_override?, platform_available?) do
    %DomainTelephonyService{
      id: stored.public_id,
      tenant_key: tenant_key,
      name: stored.name,
      ingress_key: stored.ingress_key,
      provider: stored.provider,
      provider_connection_id: stored.provider_connection_id,
      credential_id: stored.credential_id,
      credential_name: stored.credential_name,
      credential_owner:
        scoped_service_owner(
          stored,
          tenant_key,
          tenant_override?,
          platform_available?
        ),
      public_key: stored.public_key,
      outbound_number: stored.outbound_number,
      answering_machine_detection: detection(stored.answering_machine_detection),
      media_token_ttl_ms: stored.media_token_ttl_ms,
      webhook_tolerance_seconds: stored.webhook_tolerance_seconds,
      inserted_at: stored.inserted_at,
      updated_at: stored.updated_at
    }
  end

  defp scoped_service_owner(stored, tenant_key, tenant_override?, platform_available?) do
    if stored.provider == "telnyx" and stored.credential_name == "telnyx" and
         is_nil(stored.credential_id) and is_nil(stored.public_key) do
      cond do
        tenant_override? -> {:tenant, tenant_key}
        platform_available? -> :platform
        true -> nil
      end
    else
      nil
    end
  end

  defp scoped_telnyx_ownership(repo, tenant_id) do
    tenant_override? =
      repo.exists?(
        from(c in ProviderCredential,
          where:
            c.scope == "tenant" and c.tenant_id == ^tenant_id and c.provider == "telnyx" and
              c.name == "telnyx"
        )
      )

    platform_available? =
      repo.exists?(
        from(c in ProviderCredential,
          where:
            c.scope == "platform" and is_nil(c.tenant_id) and c.provider == "telnyx" and
              c.name == "telnyx"
        )
      )

    {tenant_override?, platform_available?}
  end

  defp credential_status("active"), do: :active
  defp credential_status("revoked"), do: :revoked

  defp detection("disabled"), do: :disabled
  defp detection("detect"), do: :detect

  defp repository_result(operation) do
    operation.()
  rescue
    _error in [DBConnection.ConnectionError, Postgrex.Error, RuntimeError] ->
      {:error, :repository_unavailable}
  catch
    :exit, _reason -> {:error, :repository_unavailable}
  end
end
