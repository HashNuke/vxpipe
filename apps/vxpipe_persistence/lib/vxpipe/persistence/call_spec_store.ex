defmodule Vxpipe.Persistence.CallSpecStore do
  @moduledoc "Ecto adapter for immutable call spec revisions and deployment routes."

  @behaviour Vxpipe.Calls.CallSpecRepository

  import Ecto.Query

  alias Vxpipe.Persistence.{CallSpecId, CallSpecPublications, TelnyxRouting}
  alias Ecto.Multi
  alias Vxpipe.Calls.{CallSpecRevision, CallSpecVoiceSummaries, ParticipantRoute, TelephonyRoute}
  alias Vxpipe.Persistence.Schema.{CallSpec, Tenant}
  alias Vxpipe.Persistence.Schema.CallSpecRevision, as: StoredRevision
  alias Vxpipe.Persistence.Schema.CallSpecVoiceSummary, as: StoredVoiceSummary
  alias Vxpipe.Persistence.Schema.ParticipantRoute, as: StoredRoute
  alias Vxpipe.Persistence.Schema.TelephonyRoute, as: StoredTelephonyRoute

  @impl true
  def allocate_id(repo) do
    case repo.query("SELECT nextval(pg_get_serial_sequence('call_specs', 'id'))") do
      {:ok, %{rows: [[id]]}} -> {:ok, Integer.to_string(id)}
      {:error, _reason} -> {:error, :call_spec_id_unavailable}
    end
  end

  @impl true
  def list_number_assignments(repo, tenant_key, numbers) do
    rows =
      repo.all(
        from(r in StoredTelephonyRoute,
          join: t in assoc(r, :tenant),
          join: v in assoc(r, :call_spec_revision),
          join: s in assoc(v, :call_spec),
          where:
            t.key == ^tenant_key and r.number in ^numbers and not is_nil(r.published_at) and
              s.published_revision_id == v.id,
          select: %{
            number: r.number,
            call_spec_id: type(s.id, :string),
            name: fragment("?->>'name'", v.source)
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
          join: spec in assoc(first, :call_spec),
          join: tenant in assoc(spec, :tenant),
          where:
            tenant.key == ^tenant_key and first.revision == 1 and
              fragment("?->>'name'", first.source) == ^name,
          order_by: [asc: spec.id],
          limit: 2,
          select: type(spec.id, :string)
        )
      )

    {:ok, ids}
  end

  @impl true
  def next_revision(repo, tenant_key, call_spec_id) do
    query =
      from(revision in StoredRevision,
        join: call_spec in assoc(revision, :call_spec),
        join: tenant in assoc(call_spec, :tenant),
        where:
          tenant.key == ^tenant_key and call_spec.id == ^CallSpecId.database_id(call_spec_id),
        select: max(revision.revision)
      )

    {:ok, (repo.one(query) || 0) + 1}
  end

  @impl true
  def insert_revision(repo, tenant_key, revision, routes, renames \\ %{}) do
    multi =
      Multi.new()
      |> Multi.run(:tenant, fn repo, _changes -> fetch_tenant(repo, tenant_key) end)
      |> Multi.run(:call_spec, fn repo, %{tenant: tenant} ->
        fetch_or_insert_call_spec(repo, tenant, revision.call_spec_id)
      end)
      |> Multi.run(:spec_lock, fn repo, %{call_spec: call_spec} ->
        {:ok, lock_call_spec(repo, call_spec.id)}
      end)
      |> Multi.insert(:revision, fn %{call_spec: call_spec} ->
        StoredRevision.changeset(%StoredRevision{}, %{
          call_spec_id: call_spec.id,
          revision: revision.revision,
          schema_version: revision.schema_version,
          source: revision.source,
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
      |> Multi.run(:voice_summaries, fn repo, %{call_spec: spec} ->
        if revision.revision > 1 do
          keys = Enum.map(CallSpecVoiceSummaries.voice_fields(revision.source), & &1.field_key)
          replace_voice_summaries(repo, spec.id, renames, keys)
        end

        {:ok, :maintained}
      end)

    case repo.transaction(multi) do
      {:ok,
       %{
         call_spec: call_spec,
         revision: stored_revision,
         routes: stored_routes,
         telephony_routes: stored_telephony_routes
       }} ->
        {:ok,
         to_revision(
           repo,
           call_spec,
           stored_revision,
           stored_routes,
           stored_telephony_routes,
           tenant_key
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
  def fetch_revision(repo, tenant_key, call_spec_id, revision_number) do
    query =
      from(revision in StoredRevision,
        join: call_spec in assoc(revision, :call_spec),
        join: tenant in assoc(call_spec, :tenant),
        where:
          tenant.key == ^tenant_key and call_spec.id == ^CallSpecId.database_id(call_spec_id) and
            revision.revision == ^revision_number,
        preload: [:participant_routes, :telephony_routes],
        select: {call_spec, revision}
      )

    case repo.one(query) do
      nil ->
        {:error, :not_found}

      {call_spec, revision} ->
        {:ok,
         to_revision(
           repo,
           call_spec,
           revision,
           revision.participant_routes,
           revision.telephony_routes,
           tenant_key
         )}
    end
  end

  @impl true
  def fetch_published_revision(repo, tenant_key, call_spec_id) do
    query =
      from(call_spec in CallSpec,
        join: tenant in assoc(call_spec, :tenant),
        left_join: revision in StoredRevision,
        on: revision.id == call_spec.published_revision_id,
        where:
          tenant.key == ^tenant_key and call_spec.id == ^CallSpecId.database_id(call_spec_id),
        select: {call_spec, revision}
      )

    case repo.one(query) do
      nil -> {:error, :not_found}
      {_call_spec, nil} -> {:error, :call_spec_not_published}
      {_call_spec, revision} -> fetch_revision(repo, tenant_key, call_spec_id, revision.revision)
    end
  end

  @impl true
  def publish_revision(repo, tenant_key, call_spec_id, revision_number, published_at) do
    multi =
      Multi.new()
      |> Multi.run(:telnyx_publish_lock, fn repo, _changes ->
        if repo.exists?(
             from(r in StoredTelephonyRoute,
               join: revision in assoc(r, :call_spec_revision),
               where:
                 revision.call_spec_id == ^CallSpecId.database_id(call_spec_id) and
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
          tenant -> {:ok, tenant.id}
        end
      end)
      |> Multi.run(:selection, fn repo, _changes ->
        fetch_stored_revision(repo, tenant_key, call_spec_id, revision_number)
      end)
      |> Multi.run(:changed?, fn repo, %{selection: {call_spec, revision}} ->
        live =
          if call_spec.published_revision_id,
            do: repo.get!(StoredRevision, call_spec.published_revision_id)

        {:ok, is_nil(live) or live.source != revision.source}
      end)
      |> Multi.merge(fn %{changed?: changed?, selection: selection} ->
        if changed?, do: publication_changes(selection, published_at), else: Multi.new()
      end)

    case repo.transaction(multi) do
      {:ok, %{selection: {selected_spec, revision}} = changes} ->
        call_spec = Map.get(changes, :call_spec, selected_spec)

        routes =
          repo.all(from(route in StoredRoute, where: route.call_spec_revision_id == ^revision.id))

        telephony_routes =
          repo.all(
            from(route in StoredTelephonyRoute,
              where: route.call_spec_revision_id == ^revision.id
            )
          )

        {:ok, to_revision(repo, call_spec, revision, routes, telephony_routes, tenant_key)}

      {:error, _operation, reason, _changes} ->
        {:error, reason}
    end
  end

  defp publication_changes({call_spec, revision}, published_at) do
    Multi.new()
    |> Multi.run(:number_assignments, fn repo, _changes ->
      numbers =
        repo.all(
          from(r in StoredTelephonyRoute,
            where: r.call_spec_revision_id == ^revision.id,
            select: r.number
          )
        )

      conflict? =
        repo.exists?(
          from(r in StoredTelephonyRoute,
            join: v in assoc(r, :call_spec_revision),
            join: s in assoc(v, :call_spec),
            where:
              r.tenant_id == ^call_spec.tenant_id and r.number in ^numbers and
                s.id != ^call_spec.id and not is_nil(r.published_at) and
                s.published_revision_id == v.id
          )
        )

      if conflict? or TelnyxRouting.publication_conflict?(repo, call_spec, revision),
        do: {:error, :phone_number_in_use},
        else: {:ok, :available}
    end)
    |> Multi.run(:disable_old_routes, fn repo, _changes ->
      route_query = routes_for_call_spec(call_spec.id)
      {count, _rows} = repo.update_all(route_query, set: [published_at: nil])
      {:ok, count}
    end)
    |> Multi.run(:disable_old_telephony_routes, fn repo, _changes ->
      route_query = telephony_routes_for_call_spec(call_spec.id)
      {count, _rows} = repo.update_all(route_query, set: [published_at: nil])
      {:ok, count}
    end)
    |> Multi.run(:enable_routes, fn repo, _changes ->
      route_query =
        from(route in StoredRoute, where: route.call_spec_revision_id == ^revision.id)

      {count, _rows} = repo.update_all(route_query, set: [published_at: published_at])
      {:ok, count}
    end)
    |> Multi.run(:enable_telephony_routes, fn repo, _changes ->
      route_query =
        from(route in StoredTelephonyRoute,
          where: route.call_spec_revision_id == ^revision.id
        )

      {count, _rows} = repo.update_all(route_query, set: [published_at: published_at])
      {:ok, count}
    end)
    |> Multi.update(:call_spec, fn _changes ->
      CallSpec.changeset(call_spec, %{
        published_revision_id: revision.id,
        published_version: (call_spec.published_version || 0) + 1,
        published_at: published_at
      })
    end)
    |> Multi.run(:publication, fn repo, %{call_spec: call_spec} ->
      repo.insert(%Vxpipe.Persistence.Schema.CallSpecPublication{
        call_spec_id: call_spec.id,
        call_spec_revision_id: revision.id,
        version: call_spec.published_version,
        published_at: published_at
      })
    end)
  end

  @impl true
  def resolve_route(repo, tenant_key, route_key) do
    query =
      from(route in StoredRoute,
        join: tenant in assoc(route, :tenant),
        join: revision in assoc(route, :call_spec_revision),
        join: call_spec in assoc(revision, :call_spec),
        where:
          tenant.key == ^tenant_key and route.public_id == ^route_key and
            not is_nil(route.published_at) and call_spec.published_revision_id == revision.id,
        select: {route, tenant.key, type(call_spec.id, :string), revision.revision}
      )

    case repo.one(query) do
      nil ->
        {:error, :route_unavailable}

      {route, key, call_spec_id, call_spec_revision} ->
        {:ok, to_route(route, key, call_spec_id, call_spec_revision)}
    end
  end

  @impl true
  def fetch_voice_summaries(repo, tenant_key, call_spec_id) do
    with {:ok, spec_id} <- scoped_spec_id(repo, tenant_key, call_spec_id) do
      rows =
        repo.all(
          from(summary in StoredVoiceSummary,
            where: summary.call_spec_id == ^spec_id,
            order_by: summary.field_key
          )
        )

      {:ok, Enum.map(rows, &to_voice_summary/1)}
    end
  end

  @impl true
  def upsert_voice_summary(repo, tenant_key, call_spec_id, revision, entry) do
    with {:ok, spec_id} <- scoped_spec_id(repo, tenant_key, call_spec_id) do
      case repo.transaction(fn -> guarded_voice_upsert(repo, spec_id, revision, entry) end) do
        {:ok, :ok} -> :ok
        {:ok, {:error, reason}} -> {:error, reason}
        {:error, _reason} -> {:error, :voice_summary_unavailable}
      end
    end
  rescue
    _error -> {:error, :voice_summary_unavailable}
  end

  # Only the latest revision may write rows. Historical reads resolve without
  # mutating current rows. The spec row lock serializes writers with saves.
  defp guarded_voice_upsert(repo, spec_id, revision, entry) do
    lock_call_spec(repo, spec_id)

    latest =
      repo.one(
        from(revision in StoredRevision,
          where: revision.call_spec_id == ^spec_id,
          select: max(revision.revision)
        )
      ) || 0

    if revision == latest do
      changeset =
        StoredVoiceSummary.changeset(
          %StoredVoiceSummary{},
          Map.put(entry, :call_spec_id, spec_id)
        )

      case repo.insert(changeset,
             on_conflict:
               {:replace, [:provider, :credential_name, :voice_id, :summary, :updated_at]},
             conflict_target: [:call_spec_id, :field_key]
           ) do
        {:ok, _stored} -> :ok
        {:error, _changeset} -> {:error, :voice_summary_unavailable}
      end
    else
      :ok
    end
  end

  defp lock_call_spec(repo, spec_id) do
    repo.one(from(spec in CallSpec, where: spec.id == ^spec_id, lock: "FOR UPDATE"))
  end

  # The revision transaction holds the spec lock. Delete vacated keys before
  # inserting moved rows, so chains and swaps operate on the original rows.
  defp replace_voice_summaries(repo, spec_id, renames, keep_keys) when map_size(renames) == 0 do
    repo.delete_all(
      from(s in StoredVoiceSummary,
        where: s.call_spec_id == ^spec_id and s.field_key not in ^keep_keys
      )
    )
  end

  defp replace_voice_summaries(repo, spec_id, renames, keep_keys) do
    query = from(s in StoredVoiceSummary, where: s.call_spec_id == ^spec_id)
    keep = MapSet.new(keep_keys)

    {removed, moved} =
      Enum.reduce(repo.all(query), {[], []}, fn row, {removed, moved} ->
        key = CallSpecVoiceSummaries.moved_field_key(row.field_key, renames)

        cond do
          not MapSet.member?(keep, key) ->
            {[row.field_key | removed], moved}

          key == row.field_key ->
            {removed, moved}

          true ->
            entry =
              Map.take(row, [
                :call_spec_id,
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

  defp scoped_spec_id(repo, tenant_key, call_spec_id) do
    query =
      from(spec in CallSpec,
        join: tenant in assoc(spec, :tenant),
        where: tenant.key == ^tenant_key and spec.id == ^CallSpecId.database_id(call_spec_id),
        select: spec.id
      )

    case repo.one(query) do
      nil -> {:error, :not_found}
      spec_id -> {:ok, spec_id}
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
        join: revision in assoc(route, :call_spec_revision),
        join: call_spec in assoc(revision, :call_spec),
        where:
          route.service == ^service and route.number == ^number and
            not is_nil(route.published_at) and call_spec.published_revision_id == revision.id,
        select: {route, tenant.key, type(call_spec.id, :string), revision.revision},
        limit: 2
      )

    matches = repo.all(scope_telephony_routes(query, scope))

    case matches do
      [{route, tenant_key, call_spec_id, call_spec_revision}] ->
        {:ok, to_telephony_route(route, tenant_key, call_spec_id, call_spec_revision)}

      _none_or_ambiguous ->
        {:error, :route_unavailable}
    end
  end

  defp fetch_tenant(repo, tenant_key) do
    case repo.get_by(Tenant, key: tenant_key) do
      nil -> {:error, :tenant_not_found}
      tenant -> {:ok, tenant}
    end
  end

  defp fetch_or_insert_call_spec(repo, tenant, call_spec_id) do
    id = CallSpecId.database_id(call_spec_id)

    if id == 0 do
      {:error, :not_found}
    else
      changeset = CallSpec.changeset(%CallSpec{id: id}, %{tenant_id: tenant.id})

      with {:ok, _stored} <- repo.insert(changeset, on_conflict: :nothing, conflict_target: [:id]) do
        case repo.get_by(CallSpec, tenant_id: tenant.id, id: id) do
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
          call_spec_revision_id: revision.id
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
          call_spec_revision_id: revision.id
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

  defp fetch_stored_revision(repo, tenant_key, call_spec_id, revision_number) do
    query =
      from(revision in StoredRevision,
        join: call_spec in assoc(revision, :call_spec),
        join: tenant in assoc(call_spec, :tenant),
        where:
          tenant.key == ^tenant_key and call_spec.id == ^CallSpecId.database_id(call_spec_id) and
            revision.revision == ^revision_number,
        select: {call_spec, revision}
      )

    case repo.one(query) do
      nil -> {:error, :not_found}
      selection -> {:ok, selection}
    end
  end

  defp routes_for_call_spec(call_spec_id) do
    from(route in StoredRoute,
      join: revision in assoc(route, :call_spec_revision),
      where: revision.call_spec_id == ^call_spec_id
    )
  end

  defp telephony_routes_for_call_spec(call_spec_id) do
    from(route in StoredTelephonyRoute,
      join: revision in assoc(route, :call_spec_revision),
      where: revision.call_spec_id == ^call_spec_id
    )
  end

  defp to_revision(repo, call_spec, revision, routes, telephony_routes, tenant_key) do
    published? = call_spec.published_revision_id == revision.id

    %CallSpecRevision{
      tenant_key: tenant_key,
      call_spec_id: Integer.to_string(call_spec.id),
      revision: revision.revision,
      schema_version: revision.schema_version,
      source: revision.source,
      source_digest: revision.source_digest,
      compiled_metadata: revision.compiled_metadata,
      validation_errors: revision.validation_errors,
      validation_warnings: revision.validation_warnings || [],
      routes:
        routes
        |> Enum.map(&to_route(&1, tenant_key, Integer.to_string(call_spec.id), revision.revision))
        |> Enum.sort_by(& &1.participant_ref),
      telephony_routes:
        telephony_routes
        |> Enum.map(
          &to_telephony_route(&1, tenant_key, Integer.to_string(call_spec.id), revision.revision)
        )
        |> Enum.sort_by(& &1.participant_ref),
      published_at: if(published?, do: call_spec.published_at),
      publication: CallSpecPublications.read(repo, call_spec.id),
      inserted_at: revision.inserted_at
    }
  end

  defp to_route(route, tenant_key, call_spec_id, call_spec_revision) do
    %ParticipantRoute{
      key: route.public_id,
      tenant_key: tenant_key,
      call_spec_id: call_spec_id,
      call_spec_revision: call_spec_revision,
      participant_ref: route.participant_ref,
      published_at: route.published_at
    }
  end

  defp to_telephony_route(route, tenant_key, call_spec_id, call_spec_revision) do
    %TelephonyRoute{
      tenant_key: tenant_key,
      call_spec_id: call_spec_id,
      call_spec_revision: call_spec_revision,
      participant_ref: route.participant_ref,
      service: route.service,
      number: route.number,
      published_at: route.published_at
    }
  end

  defp scope_telephony_routes(query, {:tenant, tenant_key}) do
    from([_route, tenant, _revision, _call_spec] in query,
      where: tenant.key == ^tenant_key
    )
  end
end
