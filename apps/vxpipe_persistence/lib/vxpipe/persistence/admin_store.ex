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

  @impl true
  defdelegate search_tenants(repo, scope, query, limit, offset),
    to: Vxpipe.Persistence.TenantDirectoryStore,
    as: :search

  @impl true
  defdelegate tenant_candidates(repo, scope, limit),
    to: Vxpipe.Persistence.TenantDirectoryStore,
    as: :candidates

  @impl true
  def list_tenants(repo, limit, offset) do
    page_query =
      from(tenant in Tenant,
        order_by: [desc: tenant.inserted_at, desc: tenant.key],
        limit: ^limit,
        offset: ^offset,
        select: %{
          key: tenant.key,
          name: tenant.name,
          inserted_at: tenant.inserted_at
        }
      )

    total_query = from(tenant in Tenant, select: %{value: count(tenant.id)})

    query =
      from(total in subquery(total_query),
        left_join: tenant in subquery(page_query),
        on: true,
        order_by: [desc: tenant.inserted_at, desc: tenant.key],
        select: {tenant.key, tenant.name, tenant.inserted_at, total.value}
      )

    repository_result(fn ->
      query
      |> repo.all()
      |> tenant_page()
    end)
  end

  @impl true
  def list_tenants_scoped(repo, :all, limit, offset), do: list_tenants(repo, limit, offset)
  def list_tenants_scoped(_repo, {:keys, []}, _limit, _offset), do: {:ok, {[], 0}}

  def list_tenants_scoped(repo, {:keys, keys}, limit, offset) when is_list(keys) do
    page_query =
      from(tenant in Tenant,
        where: tenant.key in ^keys,
        order_by: [desc: tenant.inserted_at, desc: tenant.key],
        limit: ^limit,
        offset: ^offset,
        select: %{
          key: tenant.key,
          name: tenant.name,
          inserted_at: tenant.inserted_at
        }
      )

    total_query =
      from(tenant in Tenant,
        where: tenant.key in ^keys,
        select: %{value: count(tenant.id)}
      )

    query =
      from(total in subquery(total_query),
        left_join: tenant in subquery(page_query),
        on: true,
        order_by: [desc: tenant.inserted_at, desc: tenant.key],
        select: {tenant.key, tenant.name, tenant.inserted_at, total.value}
      )

    repository_result(fn -> query |> repo.all() |> tenant_page() end)
  end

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
          name: fragment("?->>'name'", latest.source),
          latest_revision: latest.revision,
          published_revision: published.revision,
          published_version: flow.published_version,
          unpublished_changes: fragment("? IS DISTINCT FROM ?", latest.source, published.source),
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
    query =
      from(call in Call,
        join: tenant in Tenant,
        on: tenant.id == call.tenant_id,
        join: revision in FlowRevision,
        on: revision.id == call.flow_revision_id,
        join: flow in Flow,
        on: flow.id == revision.flow_id,
        left_join: publication in CallDetailsPublication,
        on: publication.id == call.latest_details_publication_id,
        where: tenant.key == ^tenant_key,
        order_by: [desc: call.created_at, desc: call.public_id],
        limit: ^limit,
        select:
          {call.public_id, type(flow.id, :string), fragment("?->>'name'", revision.source),
           revision.revision, call.state, call.created_at, call.started_at, call.ended_at,
           call.terminal_reason, publication.completeness}
      )

    repository_result(fn -> {:ok, Enum.map(repo.all(query), &call_summary/1)} end)
  end

  @impl true
  def fetch_call_context(repo, tenant_key, call_id) do
    repository_result(fn ->
      with {:ok, {tenant, tenant_id}} <- fetch_tenant(repo, tenant_key) do
        query =
          from(call in Call,
            join: revision in FlowRevision,
            on: revision.id == call.flow_revision_id,
            join: flow in Flow,
            on: flow.id == revision.flow_id,
            left_join: publication in CallDetailsPublication,
            on: publication.id == call.latest_details_publication_id,
            where: call.tenant_id == ^tenant_id and call.public_id == ^call_id,
            select: {
              call.public_id,
              type(flow.id, :string),
              fragment("?->>'name'", revision.source),
              revision.revision,
              call.state,
              call.created_at,
              call.started_at,
              call.ended_at,
              call.terminal_reason,
              publication.completeness
            }
          )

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
              join: spec in assoc(revision, :flow),
              where:
                r.tenant_id == ^tenant_id and spec.tenant_id == ^tenant_id and r.service in ^names and
                  not is_nil(r.published_at) and spec.published_revision_id == revision.id,
              order_by: [
                asc: r.service,
                asc: r.number,
                asc: spec.id,
                asc: r.participant_ref
              ],
              limit: 501,
              select: %{
                tenant_key: ^tenant_key,
                service: r.service,
                number: r.number,
                flow_id: type(spec.id, :string),
                flow_name: fragment("?->>'name'", revision.source),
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

  defp tenant_page([{nil, nil, nil, total}]), do: {:ok, {[], total}}

  defp tenant_page(rows) do
    {tenants, totals} =
      Enum.map_reduce(rows, [], fn {key, name, inserted_at, total}, totals ->
        {%DomainTenant{key: key, name: name, inserted_at: inserted_at}, [total | totals]}
      end)

    case Enum.uniq(totals) do
      [total] -> {:ok, {tenants, total}}
      _inconsistent -> {:error, :repository_unavailable}
    end
  end

  defp flow_page([]), do: {:error, :tenant_not_found}

  defp flow_page([
         {key, tenant_name, tenant_inserted_at, nil, nil, nil, nil, nil, nil, nil, nil, total}
       ]) do
    tenant = %DomainTenant{key: key, name: tenant_name, inserted_at: tenant_inserted_at}
    {:ok, {tenant, [], total}}
  end

  defp flow_page(rows) do
    [{key, tenant_name, tenant_inserted_at, _, _, _, _, _, _, _, _, total} | _rest] = rows
    tenant = %DomainTenant{key: key, name: tenant_name, inserted_at: tenant_inserted_at}

    flows =
      Enum.map(rows, fn {_key, _tenant_name, _tenant_inserted_at, id, name, latest_revision,
                         published_revision, published_version, unpublished_changes, call_count,
                         updated_at, ^total} ->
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
        select: {tenant.id, tenant.key, tenant.name, tenant.inserted_at}
      )

    case repo.one(query) do
      nil ->
        {:error, :tenant_not_found}

      {id, key, name, inserted_at} ->
        {:ok, {%DomainTenant{key: key, name: name, inserted_at: inserted_at}, id}}
    end
  end

  @impl true
  def search_flows(repo, tenant_key, query, limit, offset) do
    repository_result(fn ->
      with {:ok, {_tenant, tenant_id}} <- fetch_tenant(repo, tenant_key) do
        rows =
          flow_choices(tenant_id)
          |> where(
            [spec, _number, latest],
            fragment(
              "strpos(lower(coalesce(?->>'name', '')), lower(?)) > 0",
              latest.source,
              ^query
            ) or
              fragment("strpos(lower(?), lower(?)) > 0", type(spec.id, :string), ^query)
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
      asc: fragment("lower(?->>'name')", latest.source),
      asc: flow.id
    )
    |> select(
      [flow, _latest_number, latest],
      {type(flow.id, :string), fragment("?->>'name'", latest.source)}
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
            select: {type(flow.id, :string), fragment("?->>'name'", latest.source)}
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
    base_query =
      from(call in Call,
        join: revision in FlowRevision,
        on: revision.id == call.flow_revision_id,
        join: flow in Flow,
        on: flow.id == revision.flow_id,
        left_join: publication in CallDetailsPublication,
        on: publication.id == call.latest_details_publication_id,
        where: call.tenant_id == ^tenant_id
      )
      |> flow_filter(flow_id)

    page_query =
      from([call, revision, flow, publication] in base_query,
        order_by: [desc: call.created_at, desc: call.public_id],
        limit: ^limit,
        offset: ^offset,
        select: %{
          id: call.public_id,
          flow_id: type(flow.id, :string),
          flow_name: fragment("?->>'name'", revision.source),
          flow_revision: revision.revision,
          state: call.state,
          created_at: call.created_at,
          started_at: call.started_at,
          ended_at: call.ended_at,
          terminal_reason: call.terminal_reason,
          archive_state: publication.completeness
        }
      )

    total_query =
      from([call, _revision, _flow, _publication] in base_query,
        select: %{value: count(call.id)}
      )

    query =
      from(total in subquery(total_query),
        left_join: call in subquery(page_query),
        on: true,
        order_by: [desc: call.created_at, desc: call.id],
        select: {
          call.id,
          call.flow_id,
          call.flow_name,
          call.flow_revision,
          call.state,
          call.created_at,
          call.started_at,
          call.ended_at,
          call.terminal_reason,
          call.archive_state,
          total.value
        }
      )

    query
    |> repo.all()
    |> call_rows()
  end

  defp flow_filter(query, nil), do: query

  defp flow_filter(query, flow_id) do
    from([_call, _revision, flow, _publication] in query,
      where: flow.id == ^FlowId.database_id(flow_id)
    )
  end

  defp call_rows([{nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, total}]),
    do: {:ok, {[], total}}

  defp call_rows(rows) do
    {calls, totals} =
      Enum.map_reduce(rows, [], fn
        {id, flow_id, flow_name, flow_revision, state, created_at, started_at,
         ended_at, terminal_reason, archive_state, total},
        totals ->
          call =
            call_summary({
              id,
              flow_id,
              flow_name,
              flow_revision,
              state,
              created_at,
              started_at,
              ended_at,
              terminal_reason,
              archive_state
            })

          {call, [total | totals]}
      end)

    case Enum.uniq(totals) do
      [total] -> {:ok, {calls, total}}
      _inconsistent -> {:error, :repository_unavailable}
    end
  end

  defp call_summary(
         {id, flow_id, flow_name, flow_revision, state, created_at, started_at,
          ended_at, terminal_reason, archive_state}
       ) do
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
      archive_state: archive_state || :unconfirmed
    }
  end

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
