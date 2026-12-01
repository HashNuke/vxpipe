defmodule Vxpipe.Persistence.ProviderCatalogStore do
  @moduledoc "Postgres-backed provider catalogs, scoped to public data or a resolved credential."
  @behaviour Vxpipe.AgentRuntime.ProviderCatalogRepository
  import Ecto.Query
  alias Vxpipe.Persistence.Schema.{ProviderCatalog, ProviderCredential, Tenant}

  @impl true
  def fetch(repo, key, format, scope \\ :public) do
    query = from(c in ProviderCatalog, where: c.key == ^key and c.format == ^format)

    case scoped_read(query, key, scope) do
      nil ->
        :miss

      scoped ->
        case repo.one(scoped) do
          nil -> :miss
          row -> {:ok, %{value: row.value, digest: row.digest, checked_at: row.checked_at}}
        end
    end
  end

  defp scoped_read(_, "voices:cred:" <> _, :public), do: nil
  defp scoped_read(query, _, :public), do: from(c in query, where: is_nil(c.credential_id))

  defp scoped_read(query, "voices:cred:" <> id, {tenant, id, version}) do
    from(c in query,
      join: p in subquery(credential(tenant, id, version)),
      on: p.id == c.credential_id and p.version == c.credential_version
    )
  end

  defp scoped_read(_, _, _), do: nil

  defp credential(tenant, id, version) do
    from(p in ProviderCredential,
      left_join: t in Tenant,
      on: t.id == p.tenant_id,
      where:
        p.public_id == ^id and p.version == ^version and p.status == "active" and
          (p.scope == "platform" or t.key == ^tenant)
    )
  end

  @impl true
  def put(repo, key, format, value, checked_at, scope \\ :public) do
    entry = %{
      key: key,
      format: format,
      value: value,
      checked_at: checked_at,
      digest: :crypto.hash(:sha256, value)
    }

    with {:ok, entries} <- entries(entry, scope) do
      case repo.insert_all(ProviderCatalog, entries,
             conflict_target: :key,
             on_conflict: update_query()
           ) do
        {1, nil} -> :ok
        {0, nil} -> {:error, :invalid_scope}
      end
    end
  end

  defp entries(%{key: "voices:cred:" <> _}, :public), do: {:error, :invalid_scope}
  defp entries(entry, :public), do: {:ok, [entry]}

  defp entries(%{key: "voices:cred:" <> id} = entry, {tenant, id, version}) do
    source =
      from(p in credential(tenant, id, version),
        lock: fragment("FOR SHARE OF ?", p),
        select: %{
          key: type(^entry.key, :string),
          format: type(^entry.format, :integer),
          checked_at: type(^entry.checked_at, :utc_datetime_usec),
          value: type(^entry.value, :binary),
          digest: type(^entry.digest, :binary),
          credential_id: p.id,
          credential_version: p.version
        }
      )

    {:ok, source}
  end

  defp entries(_, _), do: {:error, :invalid_scope}

  defp update_query do
    from(c in ProviderCatalog,
      update: [
        set: [
          checked_at: fragment("EXCLUDED.checked_at"),
          digest: fragment("EXCLUDED.digest"),
          format: fragment("EXCLUDED.format"),
          credential_version: fragment("EXCLUDED.credential_version"),
          value:
            fragment(
              "CASE WHEN ? <> EXCLUDED.digest THEN EXCLUDED.value ELSE ? END",
              c.digest,
              c.value
            )
        ]
      ]
    )
  end
end
