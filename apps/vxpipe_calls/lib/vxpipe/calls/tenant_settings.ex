defmodule Vxpipe.Calls.TenantSettings do
  @moduledoc "Installation-authorized tenant settings for the Console."

  alias Vxpipe.Calls.{ProviderAuth, Repositories, Tenant, TenantDirectory, UserAuthorization}
  alias Vxpipe.Identity.Principal

  def fetch(%Principal{} = principal, key, options \\ []) do
    with :ok <- UserAuthorization.authorize_installation(principal, "tenants.write") do
      TenantDirectory.fetch(principal, key, options)
    end
  end

  def update(%Principal{} = principal, key, name, timezone, options \\ []) do
    with :ok <- UserAuthorization.authorize_installation(principal, "tenants.write"),
         :ok <- ProviderAuth.tenant_key(key),
         {:ok, name} <- Tenant.normalize_name(name),
         {:ok, timezone} <- Vxpipe.CallEngine.TenantTimezone.validate(timezone),
         {:ok, {module, _} = repository} <- Repositories.fetch(options, :credential_repository) do
      if Code.ensure_loaded?(module) and function_exported?(module, :update_tenant, 4),
        do: Repositories.call(repository, :update_tenant, [key, name, timezone]),
        else: {:error, :repository_unavailable}
    else
      {:error, :invalid_tenant_key} -> {:error, :tenant_not_found}
      error -> error
    end
  end
end
