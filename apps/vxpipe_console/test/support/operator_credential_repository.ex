defmodule Vxpipe.Console.Test.OperatorCredentialRepository do
  @behaviour Vxpipe.Calls.ProviderCredentialRepository

  @impl true
  def provision({owner, result}, credential, payload) do
    send(owner, {:operator_credential_created, credential, payload})
    result
  end

  @impl true
  def replace(
        {owner, result},
        tenant_key,
        credential_id,
        provider,
        auth_kind,
        payload,
        _hints,
        last_validated_at
      ) do
    send(
      owner,
      {:operator_credential_replaced, tenant_key, credential_id, provider, auth_kind, payload,
       last_validated_at}
    )

    result
  end

  @impl true
  def list_bindings({owner, result}, scope) do
    send(owner, {:operator_bindings_requested, scope})
    result
  end

  @impl true
  def get_binding({owner, result}, scope, provider, name) do
    send(owner, {:operator_binding_requested, scope, provider, name})

    with {:ok, directory} <- result do
      {:ok,
       Map.update!(directory, :bindings, fn bindings ->
         Enum.filter(bindings, &(&1.provider == provider and &1.name == name))
       end)}
    end
  end

  @impl true
  def delete({owner, result}, scope, id) do
    send(owner, {:operator_credential_deleted, scope, id})
    result
  end

  @impl true
  def list(_context, _tenant_key), do: {:error, :not_implemented}

  @impl true
  def resolve(_context, _tenant_key, _provider, _name), do: {:error, :not_implemented}

  @impl true
  def resolve_owned({_caller, {:ok, resolved}}, scope, id) do
    if resolved.credential.id == id and
         Vxpipe.Calls.ProviderCredential.owner(resolved.credential) ==
           Vxpipe.Calls.ProviderCredential.owner_tag(scope),
       do: {:ok, resolved},
       else: {:error, :provider_credential_not_found}
  end

  @impl true
  def with_active(_context, _tenant_key, _requirements, operation), do: operation.()
end
