defmodule Vxpipe.Persistence.TenantDirectoryStore do
  @moduledoc "Scoped, bounded tenant lookup for browser navigation."

  import Ecto.Query

  alias Vxpipe.Calls.Tenant, as: DomainTenant
  alias Vxpipe.Persistence.Schema.Tenant

  def search(repo, scope, query, limit, offset) do
    filtered =
      scope
      |> scoped_query()
      |> where(
        [tenant],
        fragment("strpos(lower(?), lower(?)) > 0", tenant.name, ^query) or
          fragment("strpos(lower(?), lower(?)) > 0", tenant.key, ^query)
      )

    page =
      filtered
      |> ordered()
      |> limit(^limit)
      |> offset(^offset)
      |> project_tenant()

    page_with_total(repo, filtered, page, directory_order())
  end

  def list(_repo, {:keys, []}, _limit, _offset), do: {:ok, {[], 0}}

  def list(repo, scope, limit, offset) do
    filtered = scoped_query(scope)

    page =
      from(tenant in filtered,
        order_by: [desc: tenant.inserted_at, desc: tenant.key],
        limit: ^limit,
        offset: ^offset
      )
      |> project_tenant()

    page_with_total(repo, filtered, page,
      desc: dynamic([_, tenant], tenant.inserted_at),
      desc: dynamic([_, tenant], tenant.key)
    )
  end

  defp directory_order do
    [
      asc: dynamic([_, tenant], fragment("lower(?)", tenant.name)),
      asc: dynamic([_, tenant], tenant.key)
    ]
  end

  defp page_with_total(repo, filtered, page, sort_order) do
    totals = select(filtered, [tenant], %{value: count(tenant.id)})

    combined =
      from(total in subquery(totals),
        left_join: tenant in subquery(page),
        on: true,
        order_by: ^sort_order,
        select: {tenant.key, tenant.name, tenant.timezone, tenant.inserted_at, total.value}
      )

    repository_result(fn ->
      rows = repo.all(combined)
      [{_, _, _, _, total} | _] = rows

      tenants =
        for {key, name, timezone, inserted_at, _} <- rows,
            not is_nil(key),
            do: %DomainTenant{key: key, name: name, timezone: timezone, inserted_at: inserted_at}

      {:ok, {tenants, total}}
    end)
  end

  def candidates(repo, scope, limit) do
    query =
      from(t in ordered(scoped_query(scope)),
        left_join: setup in Vxpipe.Persistence.Schema.InstallationSetup,
        on: setup.demo_tenant_id == t.id,
        limit: ^limit,
        select: {t, not is_nil(setup.key) and not setup.onboarding_complete}
      )

    repository_result(fn ->
      {:ok,
       Enum.map(repo.all(query), fn {tenant, pending} ->
         %DomainTenant{
           onboarding_pending: pending,
           key: tenant.key,
           name: tenant.name,
           timezone: tenant.timezone,
           inserted_at: tenant.inserted_at
         }
       end)}
    end)
  end

  defp scoped_query(:all), do: from(tenant in Tenant)
  defp scoped_query({:keys, keys}), do: from(tenant in Tenant, where: tenant.key in ^keys)

  defp ordered(query),
    do: order_by(query, [tenant], asc: fragment("lower(?)", tenant.name), asc: tenant.key)

  defp project_tenant(query) do
    from([tenant] in query,
      select: %{
        key: tenant.key,
        name: tenant.name,
        timezone: tenant.timezone,
        inserted_at: tenant.inserted_at
      }
    )
  end

  defp repository_result(operation) do
    operation.()
  rescue
    _error in [DBConnection.ConnectionError, Postgrex.Error, RuntimeError] ->
      {:error, :repository_unavailable}
  catch
    :exit, _reason -> {:error, :repository_unavailable}
  end
end
