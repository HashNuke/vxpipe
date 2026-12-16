defmodule Vxpipe.Persistence.VariableGrants do
  @moduledoc "Explicit per-flow field grants for ordinary tenant calls keys."
  import Ecto.Query
  alias Vxpipe.Persistence.{FlowId, VariableWriteScope}
  alias Vxpipe.Persistence.Schema.{ApiKey, Flow, VariableWriteGrant}

  @doc "Read existing grants without exposing unrelated flows or any key material."
  def list(repo, tenant, key_id) do
    with {:ok, scope} <- active_key(tenant, key_id),
         [_ | _] = rows <-
           repo.all(
             from([k, t] in scope,
               left_join: g in VariableWriteGrant,
               on: g.api_key_id == k.id,
               left_join: f in Flow,
               on: f.id == g.flow_id and f.tenant_id == t.id,
               order_by: [asc: f.id],
               select: {f.id, g.fields}
             )
           ) do
      {:ok,
       for(
         {id, fields} when is_integer(id) <- rows,
         VariableWriteScope.valid?(fields),
         do: %{flow_id: Integer.to_string(id), fields: fields}
       )}
    else
      _ -> {:error, :forbidden}
    end
  end

  def fetch(repo, tenant, key_id, flow_id) do
    with {:ok, scope} <- scope(tenant, key_id, flow_id),
         fields when is_map(fields) <-
           repo.one(
             from([k, _, f] in scope,
               join: g in VariableWriteGrant,
               on: g.api_key_id == k.id and g.flow_id == f.id,
               select: g.fields
             )
           ),
         true <- VariableWriteScope.valid?(fields) do
      {:ok, fields}
    else
      _ -> {:error, :forbidden}
    end
  end

  def replace(repo, tenant, key_id, flow_id, fields) do
    with action when action != :invalid <-
           change(fields == %{}, VariableWriteScope.valid?(fields)),
         {:ok, scope} <- scope(tenant, key_id, flow_id),
         {key, flow} <- repo.one(from([k, _, f] in scope, select: {k.id, f.id})) do
      apply_change(action, repo, key, flow, fields)
    else
      :invalid -> {:error, :invalid_grant}
      _ -> {:error, :forbidden}
    end
  end

  @doc false
  def change(true, _), do: :revoke
  def change(false, true), do: :replace
  def change(false, false), do: :invalid

  defp apply_change(:revoke, repo, key, flow, _fields) do
    repo.delete_all(
      from(g in VariableWriteGrant, where: g.api_key_id == ^key and g.flow_id == ^flow)
    )

    :ok
  end

  defp apply_change(:replace, repo, key, flow, fields) do
    grant = %VariableWriteGrant{api_key_id: key, flow_id: flow, fields: fields}

    with {:ok, _} <-
           repo.insert(grant,
             on_conflict: {:replace, [:fields]},
             conflict_target: [:api_key_id, :flow_id]
           ),
         do: :ok
  end

  defp scope(tenant, key_id, flow_id) do
    with {:ok, key} <- active_key(tenant, key_id) do
      {:ok,
       from([_, t] in key,
         join: f in Flow,
         on: f.tenant_id == t.id and f.id == ^FlowId.database_id(flow_id)
       )}
    end
  end

  defp active_key(tenant, key_id) do
    with true <- is_binary(tenant) and Regex.match?(~r/\A[A-Za-z0-9_-]{16}\z/, tenant),
         {:ok, id} <- Ecto.UUID.cast(key_id) do
      {:ok,
       from(k in ApiKey,
         join: t in assoc(k, :tenant),
         where:
           t.key == ^tenant and k.public_id == ^id and
             is_nil(k.revoked_at) and "calls" in k.scopes
       )}
    end
  end
end
