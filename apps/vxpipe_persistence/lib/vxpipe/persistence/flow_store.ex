defmodule Vxpipe.Persistence.FlowStore do
  @moduledoc "Ecto adapter for immutable flow revisions and deployment routes."

  @behaviour Vxpipe.Calls.FlowRepository

  import Ecto.Query

  alias Vxpipe.Persistence.{DataDestinationRetirement, FlowId, FlowPublications, TelnyxRouting}
  alias Ecto.Multi
  alias Vxpipe.Calls.{FlowRevision, FlowVoiceSummaries, ParticipantRoute, TelephonyRoute}
  alias Vxpipe.Persistence.Schema.{Flow, Tenant}
  alias Vxpipe.Persistence.Schema.FlowRevision, as: StoredRevision
  alias Vxpipe.Persistence.Schema.FlowVoiceSummary, as: StoredVoiceSummary
  alias Vxpipe.Persistence.Schema.ParticipantRoute, as: StoredRoute
  alias Vxpipe.Persistence.Schema.TelephonyRoute, as: StoredTelephonyRoute

  @impl true
  def allocate_id(repo) do
    case repo.query("SELECT nextval(pg_get_serial_sequence('flows', 'id'))") do
      {:ok, %{rows: [[id]]}} -> {:ok, Integer.to_string(id)}
      {:error, _reason} -> {:error, :flow_id_unavailable}
    end
  end

  @impl true
  def list_number_assignments(repo, tenant_key, numbers) do
    rows =
      repo.all(
        from(r in StoredTelephonyRoute,
          join: t in assoc(r, :tenant),
          join: v in assoc(r, :flow_revision),
          join: s in assoc(v, :flow),
          where:
            t.key == ^tenant_key and r.number in ^numbers and not is_nil(r.published_at) and
              s.published_revision_id == v.id,
          select: %{
            number: r.number,
            flow_id: type(s.id, :string),
            name: fragment("?->>'name'", v.flow_definition)
          }
        )
      )

    {:ok, rows}
  end

  @impl true
  def find_by_original_name(repo, tenant_key, name) do
    ids =
      repo.all(
        from(first in StoredRevision,
          join: flow in assoc(first, :flow),
          join: tenant in assoc(flow, :tenant),
          where:
            tenant.key == ^tenant_key and first.revision == 1 and
              fragment("?->>'name'", first.flow_definition) == ^name,
          order_by: [asc: flow.id],
          limit: 2,
          select: type(flow.id, :string)
        )
      )

    {:ok, ids}
  end

  @impl true
  def participant_key_floor(repo, tenant_key, flow_id, through_revision) do
    query =
      from(revision in StoredRevision,
        join: flow in assoc(revision, :flow),
        join: tenant in assoc(flow, :tenant),
        where:
          tenant.key == ^tenant_key and flow.id == ^FlowId.database_id(flow_id) and
            revision.revision <= ^through_revision,
        select:
          max(
            fragment(
              """
              greatest((?->>'participant_key_sequence')::bigint,
                (select max(n) from (
                   select case when ref ~ '^p[1-9][0-9]{0,15}$' then substring(ref from 2)::bigint end as n
                   from jsonb_object_keys(?->'participants') as refs(ref)
                 ) numbered where n <= 9007199254740991))
              """,
              revision.flow_definition,
              revision.flow_definition
            )
          )
      )

    {:ok, repo.one(query) || 0}
  end

  @impl true
  def next_revision(repo, tenant_key, flow_id) do
    query =
      from(revision in StoredRevision,
        join: flow in assoc(revision, :flow),
        join: tenant in assoc(flow, :tenant),
        where: tenant.key == ^tenant_key and flow.id == ^FlowId.database_id(flow_id),
        select: max(revision.revision)
      )

    {:ok, (repo.one(query) || 0) + 1}
  end

  @impl true
  def insert_revision(repo, tenant_key, revision, routes, renames \\ %{}) do
    multi =
      Multi.new()
      |> Multi.run(:tenant, fn repo, _changes -> fetch_tenant(repo, tenant_key) end)
      |> Multi.run(:flow, fn repo, %{tenant: tenant} ->
        fetch_or_insert_flow(repo, tenant, revision.flow_id)
      end)
      |> Multi.run(:flow_lock, fn repo, %{flow: flow} ->
        {:ok, lock_flow(repo, flow.id)}
      end)
      |> Multi.insert(:revision, fn %{flow: flow} ->
        StoredRevision.changeset(%StoredRevision{}, %{
          flow_id: flow.id,
          revision: revision.revision,
          schema_version: revision.schema_version,
          flow_definition: revision.flow_definition,
          source_digest: revision.source_digest,
          compiled_metadata: revision.compiled_metadata,
          validation_errors: revision.validation_errors,
          validation_warnings: revision.validation_warnings
        })
      end)
      |> Multi.run(:routes, fn repo, %{tenant: tenant, revision: stored_revision} ->
        insert_routes(repo, tenant, stored_revision, routes)
      end)
      |> Multi.run(:telephony_routes, fn repo, %{tenant: tenant, revision: stored_revision} ->
        insert_telephony_routes(repo, tenant, stored_revision, revision.telephony_routes)
      end)
      |> Multi.run(:webhooks, fn repo, %{tenant: tenant} ->
        DataDestinationRetirement.reconcile(repo, tenant.id)
      end)
      |> Multi.run(:voice_summaries, fn repo, %{flow: flow} ->
        if revision.revision > 1 do
          keys = Enum.map(FlowVoiceSummaries.voice_fields(revision.flow_definition), & &1.field_key)
          replace_voice_summaries(repo, flow.id, renames, keys)
        end

        {:ok, :maintained}
      end)

    case repo.transaction(multi) do
      {:ok,
       %{
         flow: flow,
         revision: stored_revision,
         routes: stored_routes,
         telephony_routes: stored_telephony_routes,
         tenant: tenant
       }} ->
        {:ok,
         to_revision(
           repo,
           flow,
           stored_revision,
           stored_routes,
           stored_telephony_routes,
           tenant_key,
           tenant.timezone
         )}

      {:error, :revision, changeset, _changes} ->
        if Keyword.has_key?(changeset.errors, :revision),
          do: {:error, :revision_conflict},
          else: {:error, :revision_insert_failed}

      {:error, _operation, reason, _changes} ->
        {:error, reason}
    end
  rescue
    Postgrex.Error -> {:error, :revision_insert_failed}
  end

  @impl true
  def fetch_revision(repo, tenant_key, flow_id, revision_number) do
    query =
      from(revision in StoredRevision,
        join: flow in assoc(revision, :flow),
        join: tenant in assoc(flow, :tenant),
        where:
          tenant.key == ^tenant_key and flow.id == ^FlowId.database_id(flow_id) and
            revision.revision == ^revision_number,
        preload: [:participant_routes, :telephony_routes],
        select: {flow, revision, tenant.timezone}
      )

    case repo.one(query) do
      nil ->
        {:error, :not_found}

      {flow, revision, timezone} ->
        {:ok,
         to_revision(
           repo,
           flow,
           revision,
           revision.participant_routes,
           revision.telephony_routes,
           tenant_key,
           timezone
         )}
    end
  end

  @impl true
  def fetch_published_revision(repo, tenant_key, flow_id) do
    query =
      from(flow in Flow,
        join: tenant in assoc(flow, :tenant),
        left_join: revision in StoredRevision,
        on: revision.id == flow.published_revision_id,
        where: tenant.key == ^tenant_key and flow.id == ^FlowId.database_id(flow_id),
        select: {flow, revision}
      )

    case repo.one(query) do
      nil -> {:error, :not_found}
      {_flow, nil} -> {:error, :flow_not_published}
      {_flow, revision} -> fetch_revision(repo, tenant_key, flow_id, revision.revision)
    end
  end

  @impl true
  def update_validation_errors(repo, tenant_key, flow_id, number, errors) do
    with {:ok, {_flow, revision, _timezone}} <-
           fetch_stored_revision(repo, tenant_key, flow_id, number),
         {:ok, _updated} <-
           repo.update(Ecto.Changeset.change(revision, validation_errors: errors)) do
      :ok
    end
  end

  @impl true
  def publish_revision(repo, tenant_key, flow_id, revision_number, published_at) do
    multi =
      Multi.new()
      |> Multi.run(:telnyx_publish_lock, fn repo, _changes ->
        if repo.exists?(
             from(r in StoredTelephonyRoute,
               join: revision in assoc(r, :flow_revision),
               where:
                 revision.flow_id == ^FlowId.database_id(flow_id) and
                   revision.revision == ^revision_number
             )
           ) do
          TelnyxRouting.lock(repo, :publish)
        end

        {:ok, :locked}
      end)
      |> Multi.run(:tenant_publish_lock, fn repo, _changes ->
        case repo.one(from(t in Tenant, where: t.key == ^tenant_key, lock: "FOR NO KEY UPDATE")) do
          nil -> {:error, :tenant_not_found}
          tenant -> {:ok, tenant}
        end
      end)
      |> Multi.run(:selection, fn repo, _changes ->
        fetch_stored_revision(repo, tenant_key, flow_id, revision_number)
      end)
      |> Multi.run(:changed?, fn repo, %{selection: {flow, revision, _timezone}} ->
        live =
          if flow.published_revision_id,
            do: repo.get!(StoredRevision, flow.published_revision_id)

        {:ok, is_nil(live) or live.flow_definition != revision.flow_definition}
      end)
      |> Multi.merge(fn %{changed?: changed?, selection: selection} ->
        if changed?, do: publication_changes(selection, published_at), else: Multi.new()
      end)

    case repo.transaction(multi) do
      {:ok, %{selection: {selected_flow, revision, timezone}} = changes} ->
        flow = Map.get(changes, :flow, selected_flow)

        routes =
          repo.all(from(route in StoredRoute, where: route.flow_revision_id == ^revision.id))

        telephony_routes =
          repo.all(
            from(route in StoredTelephonyRoute,
              where: route.flow_revision_id == ^revision.id
            )
          )

        {:ok, to_revision(repo, flow, revision, routes, telephony_routes, tenant_key, timezone)}

      {:error, _operation, reason, _changes} ->
        {:error, reason}
    end
  end

  defp publication_changes({flow, revision, _timezone}, published_at) do
    Multi.new()
    |> Multi.run(:number_assignments, fn repo, _changes ->
      numbers =
        repo.all(
          from(r in StoredTelephonyRoute,
            where: r.flow_revision_id == ^revision.id,
            select: r.number
          )
        )

      conflict? =
        repo.exists?(
          from(r in StoredTelephonyRoute,
            join: v in assoc(r, :flow_revision),
            join: s in assoc(v, :flow),
            where:
              r.tenant_id == ^flow.tenant_id and r.number in ^numbers and
                s.id != ^flow.id and not is_nil(r.published_at) and
                s.published_revision_id == v.id
          )
        )

      if conflict? or TelnyxRouting.publication_conflict?(repo, flow, revision),
        do: {:error, :phone_number_in_use},
        else: {:ok, :available}
    end)
    |> Multi.run(:disable_old_routes, fn repo, _changes ->
      route_query = routes_for_flow(flow.id)
      {count, _rows} = repo.update_all(route_query, set: [published_at: nil])
      {:ok, count}
    end)
    |> Multi.run(:disable_old_telephony_routes, fn repo, _changes ->
      route_query = telephony_routes_for_flow(flow.id)
      {count, _rows} = repo.update_all(route_query, set: [published_at: nil])
      {:ok, count}
    end)
    |> Multi.run(:enable_routes, fn repo, _changes ->
      route_query =
        from(route in StoredRoute, where: route.flow_revision_id == ^revision.id)

      {count, _rows} = repo.update_all(route_query, set: [published_at: published_at])
      {:ok, count}
    end)
    |> Multi.run(:enable_telephony_routes, fn repo, _changes ->
      route_query =
        from(route in StoredTelephonyRoute,
          where: route.flow_revision_id == ^revision.id
        )

      {count, _rows} = repo.update_all(route_query, set: [published_at: published_at])
      {:ok, count}
    end)
    |> Multi.update(:flow, fn _changes ->
      Flow.changeset(flow, %{
        published_revision_id: revision.id,
        published_version: (flow.published_version || 0) + 1,
        published_at: published_at
      })
    end)
    |> Multi.run(:webhooks, fn repo, %{flow: flow} ->
      DataDestinationRetirement.reconcile(repo, flow.tenant_id)
    end)
    |> Multi.run(:publication, fn repo, %{flow: flow} ->
      repo.insert(%Vxpipe.Persistence.Schema.FlowPublication{
        flow_id: flow.id,
        flow_revision_id: revision.id,
        version: flow.published_version,
        published_at: published_at
      })
    end)
  end

  @impl true
  def resolve_route(repo, tenant_key, route_key) do
    query =
      from(route in StoredRoute,
        join: tenant in assoc(route, :tenant),
        join: revision in assoc(route, :flow_revision),
        join: flow in assoc(revision, :flow),
        where:
          tenant.key == ^tenant_key and route.public_id == ^route_key and
            not is_nil(route.published_at) and flow.published_revision_id == revision.id,
        select: {route, tenant.key, type(flow.id, :string), revision.revision}
      )

    case repo.one(query) do
      nil ->
        {:error, :route_unavailable}

      {route, key, flow_id, flow_revision} ->
        {:ok, to_route(route, key, flow_id, flow_revision)}
    end
  end

  @impl true
  def fetch_voice_summaries(repo, tenant_key, flow_id) do
    with {:ok, database_flow_id} <- scoped_flow_id(repo, tenant_key, flow_id) do
      rows =
        repo.all(
          from(summary in StoredVoiceSummary,
            where: summary.flow_id == ^database_flow_id,
            order_by: summary.field_key
          )
        )

      {:ok, Enum.map(rows, &to_voice_summary/1)}
    end
  end

  @impl true
  def upsert_voice_summary(repo, tenant_key, flow_id, revision, entry) do
    with {:ok, database_flow_id} <- scoped_flow_id(repo, tenant_key, flow_id) do
      case repo.transaction(fn ->
             guarded_voice_upsert(repo, database_flow_id, revision, entry)
           end) do
        {:ok, :ok} -> :ok
        {:ok, {:error, reason}} -> {:error, reason}
        {:error, _reason} -> {:error, :voice_summary_unavailable}
      end
    end
  rescue
    _error -> {:error, :voice_summary_unavailable}
  end

  # Only the latest revision may write rows. Historical reads resolve without
  # mutating current rows. The flow row lock serializes writers with saves.
  defp guarded_voice_upsert(repo, database_flow_id, revision, entry) do
    lock_flow(repo, database_flow_id)

    latest =
      repo.one(
        from(revision in StoredRevision,
          where: revision.flow_id == ^database_flow_id,
          select: max(revision.revision)
        )
      ) || 0

    if revision == latest do
      changeset =
        StoredVoiceSummary.changeset(
          %StoredVoiceSummary{},
          Map.put(entry, :flow_id, database_flow_id)
        )

      case repo.insert(changeset,
             on_conflict:
               {:replace, [:provider, :credential_name, :voice_id, :summary, :updated_at]},
             conflict_target: [:flow_id, :field_key]
           ) do
        {:ok, _stored} -> :ok
        {:error, _changeset} -> {:error, :voice_summary_unavailable}
      end
    else
      :ok
    end
  end

  defp lock_flow(repo, database_flow_id) do
    repo.one(from(flow in Flow, where: flow.id == ^database_flow_id, lock: "FOR UPDATE"))
  end

  # The revision transaction holds the flow lock. Delete vacated keys before
  # inserting moved rows, so chains and swaps operate on the original rows.
  defp replace_voice_summaries(repo, database_flow_id, renames, keep_keys)
       when map_size(renames) == 0 do
    repo.delete_all(
      from(s in StoredVoiceSummary,
        where: s.flow_id == ^database_flow_id and s.field_key not in ^keep_keys
      )
    )
  end

  defp replace_voice_summaries(repo, database_flow_id, renames, keep_keys) do
    query = from(s in StoredVoiceSummary, where: s.flow_id == ^database_flow_id)
    keep = MapSet.new(keep_keys)

    {removed, moved} =
      Enum.reduce(repo.all(query), {[], []}, fn row, {removed, moved} ->
        key = FlowVoiceSummaries.moved_field_key(row.field_key, renames)

        cond do
          not MapSet.member?(keep, key) ->
            {[row.field_key | removed], moved}

          key == row.field_key ->
            {removed, moved}

          true ->
            entry =
              Map.take(row, [
                :flow_id,
                :provider,
                :credential_name,
                :voice_id,
                :summary,
                :updated_at
              ])

            {[row.field_key | removed], [Map.put(entry, :field_key, key) | moved]}
        end
      end)

    repo.delete_all(from(s in query, where: s.field_key in ^removed))
    repo.insert_all(StoredVoiceSummary, moved)
  end

  defp scoped_flow_id(repo, tenant_key, flow_id) do
    query =
      from(flow in Flow,
        join: tenant in assoc(flow, :tenant),
        where: tenant.key == ^tenant_key and flow.id == ^FlowId.database_id(flow_id),
        select: flow.id
      )

    case repo.one(query) do
      nil -> {:error, :not_found}
      database_flow_id -> {:ok, database_flow_id}
    end
  end

  defp to_voice_summary(row) do
    %{
      field_key: row.field_key,
      provider: row.provider,
      credential_name: row.credential_name,
      voice_id: row.voice_id,
      summary: row.summary,
      updated_at: row.updated_at
    }
  end

  @impl true
  def resolve_telephony_route(repo, scope, service, number) do
    query =
      from(route in StoredTelephonyRoute,
        join: tenant in assoc(route, :tenant),
        join: revision in assoc(route, :flow_revision),
        join: flow in assoc(revision, :flow),
        where:
          route.service == ^service and route.number == ^number and
            not is_nil(route.published_at) and flow.published_revision_id == revision.id,
        select: {route, tenant.key, type(flow.id, :string), revision.revision},
        limit: 2
      )

    matches = repo.all(scope_telephony_routes(query, scope))

    case matches do
      [{route, tenant_key, flow_id, flow_revision}] ->
        {:ok, to_telephony_route(route, tenant_key, flow_id, flow_revision)}

      _none_or_ambiguous ->
        {:error, :route_unavailable}
    end
  end

  defp fetch_tenant(repo, tenant_key) do
    case repo.one(from(t in Tenant, where: t.key == ^tenant_key, lock: "FOR NO KEY UPDATE")) do
      nil -> {:error, :tenant_not_found}
      tenant -> {:ok, tenant}
    end
  end

  defp fetch_or_insert_flow(repo, tenant, flow_id) do
    id = FlowId.database_id(flow_id)

    if id == 0 do
      {:error, :not_found}
    else
      changeset = Flow.changeset(%Flow{id: id}, %{tenant_id: tenant.id})

      with {:ok, _stored} <- repo.insert(changeset, on_conflict: :nothing, conflict_target: [:id]) do
        case repo.get_by(Flow, tenant_id: tenant.id, id: id) do
          nil -> {:error, :not_found}
          stored -> {:ok, stored}
        end
      end
    end
  end

  defp insert_routes(repo, tenant, revision, routes) do
    Enum.reduce_while(routes, {:ok, []}, fn route, {:ok, stored_routes} ->
      changeset =
        StoredRoute.changeset(%StoredRoute{}, %{
          public_id: route.key,
          participant_ref: route.participant_ref,
          published_at: nil,
          tenant_id: tenant.id,
          flow_revision_id: revision.id
        })

      case repo.insert(changeset) do
        {:ok, stored} ->
          {:cont, {:ok, [stored | stored_routes]}}

        {:error, changeset} ->
          reason =
            if Keyword.has_key?(changeset.errors, :public_id),
              do: :participant_route_key_conflict,
              else: :participant_route_insert_failed

          {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, stored_routes} -> {:ok, Enum.reverse(stored_routes)}
      {:error, _reason} = error -> error
    end
  end

  defp insert_telephony_routes(repo, tenant, revision, routes) do
    Enum.reduce_while(routes, {:ok, []}, fn route, {:ok, stored_routes} ->
      changeset =
        StoredTelephonyRoute.changeset(%StoredTelephonyRoute{}, %{
          participant_ref: route.participant_ref,
          service: route.service,
          number: route.number,
          published_at: nil,
          tenant_id: tenant.id,
          flow_revision_id: revision.id
        })

      case repo.insert(changeset) do
        {:ok, stored} ->
          {:cont, {:ok, [stored | stored_routes]}}

        {:error, _changeset} ->
          {:halt, {:error, :telephony_route_insert_failed}}
      end
    end)
    |> case do
      {:ok, stored_routes} -> {:ok, Enum.reverse(stored_routes)}
      {:error, _reason} = error -> error
    end
  end

  defp fetch_stored_revision(repo, tenant_key, flow_id, revision_number) do
    query =
      from(revision in StoredRevision,
        join: flow in assoc(revision, :flow),
        join: tenant in assoc(flow, :tenant),
        where:
          tenant.key == ^tenant_key and flow.id == ^FlowId.database_id(flow_id) and
            revision.revision == ^revision_number,
        select: {flow, revision, tenant.timezone}
      )

    case repo.one(query) do
      nil -> {:error, :not_found}
      selection -> {:ok, selection}
    end
  end

  defp routes_for_flow(flow_id) do
    from(route in StoredRoute,
      join: revision in assoc(route, :flow_revision),
      where: revision.flow_id == ^flow_id
    )
  end

  defp telephony_routes_for_flow(flow_id) do
    from(route in StoredTelephonyRoute,
      join: revision in assoc(route, :flow_revision),
      where: revision.flow_id == ^flow_id
    )
  end

  defp to_revision(repo, flow, revision, routes, telephony_routes, tenant_key, timezone) do
    published? = flow.published_revision_id == revision.id

    %FlowRevision{
      tenant_key: tenant_key,
      tenant_timezone: timezone || "UTC",
      flow_id: Integer.to_string(flow.id),
      revision: revision.revision,
      schema_version: revision.schema_version,
      flow_definition: revision.flow_definition,
      source_digest: revision.source_digest,
      compiled_metadata: revision.compiled_metadata,
      validation_errors: revision.validation_errors,
      validation_warnings: revision.validation_warnings || [],
      routes:
        routes
        |> Enum.map(&to_route(&1, tenant_key, Integer.to_string(flow.id), revision.revision))
        |> Enum.sort_by(& &1.participant_ref),
      telephony_routes:
        telephony_routes
        |> Enum.map(
          &to_telephony_route(&1, tenant_key, Integer.to_string(flow.id), revision.revision)
        )
        |> Enum.sort_by(& &1.participant_ref),
      published_at: if(published?, do: flow.published_at),
      publication: FlowPublications.read(repo, flow.id),
      inserted_at: revision.inserted_at
    }
  end

  defp to_route(route, tenant_key, flow_id, flow_revision) do
    %ParticipantRoute{
      key: route.public_id,
      tenant_key: tenant_key,
      flow_id: flow_id,
      flow_revision: flow_revision,
      participant_ref: route.participant_ref,
      published_at: route.published_at
    }
  end

  defp to_telephony_route(route, tenant_key, flow_id, flow_revision) do
    %TelephonyRoute{
      tenant_key: tenant_key,
      flow_id: flow_id,
      flow_revision: flow_revision,
      participant_ref: route.participant_ref,
      service: route.service,
      number: route.number,
      published_at: route.published_at
    }
  end

  defp scope_telephony_routes(query, {:tenant, tenant_key}) do
    from([_route, tenant, _revision, _flow] in query,
      where: tenant.key == ^tenant_key
    )
  end
end
