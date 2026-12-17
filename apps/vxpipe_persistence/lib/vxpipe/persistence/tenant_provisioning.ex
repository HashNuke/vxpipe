defmodule Vxpipe.Persistence.TenantProvisioning do
  @moduledoc "Inserts the tenant and its initial webhook key in the caller's transaction."

  alias Vxpipe.Persistence.Schema.Tenant
  alias Vxpipe.Persistence.TenantWebhookKeys

  def insert(repo, candidate) do
    changes = Tenant.changeset(%Tenant{}, %{key: candidate.key, name: candidate.name})

    with {:ok, tenant} <- repo.insert(changes),
         :ok <- TenantWebhookKeys.provision(TenantWebhookKeys.configured(repo), tenant) do
      {:ok, tenant}
    else
      {:error, %Ecto.Changeset{errors: errors}} ->
        if Keyword.has_key?(errors, :key),
          do: {:error, :tenant_key_conflict},
          else: {:error, :tenant_insert_failed}

      {:error, _} ->
        {:error, :tenant_creation_unavailable}
    end
  end
end
