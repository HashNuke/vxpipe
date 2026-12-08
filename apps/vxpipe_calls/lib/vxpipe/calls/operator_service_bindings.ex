defmodule Vxpipe.Calls.OperatorServiceBindings do
  @moduledoc "Installation- or user-authorized effective provider inventory."
  alias Vxpipe.Calls.{
    EffectiveServiceBindings,
    InstallationOperator,
    ProviderAuth,
    ProviderVisibility,
    UserAuthorization
  }

  alias Vxpipe.Identity.Principal, as: UserPrincipal

  def list(%UserPrincipal{} = principal, :platform, options) when is_list(options),
    do: read(principal, :platform, &EffectiveServiceBindings.list(&1, options), nil)

  def list(%UserPrincipal{} = principal, {:tenant, tenant_key} = scope, options)
      when is_list(options) do
    list(principal, tenant_key, options) |> wrap_scope(scope)
  end

  def list(%UserPrincipal{} = principal, tenant_key, options)
      when is_binary(tenant_key) and is_list(options),
      do: read(principal, tenant_key, &EffectiveServiceBindings.list(&1, options), nil)

  def list(%InstallationOperator{grant: :installation_operator}, scope, options) do
    with {:ok, directory} <- EffectiveServiceBindings.list(scope, options) do
      {:ok,
       ProviderVisibility.directory(
         directory,
         model_catalog(nil),
         ProviderVisibility.hidden_ids()
       )}
    end
  end

  def list(_authority, _scope, _options), do: {:error, :installation_operator_required}

  @doc "One binding with only that provider's model catalog, for a connection modal."
  def get(%UserPrincipal{} = principal, scope, provider, name, options)
      when (scope == :platform or is_binary(scope)) and is_binary(provider) and is_binary(name) and
             is_list(options),
      do:
        read(
          principal,
          scope,
          &EffectiveServiceBindings.get(&1, provider, name, options),
          provider
        )

  def get(_authority, _scope, _provider, _name, _options),
    do: {:error, :installation_operator_required}

  defp read(principal, :platform, fetch, provider) do
    with :ok <- UserAuthorization.authorize_installation(principal, "platform_services.read"),
         {:ok, directory} <- fetch.(:platform) do
      {:ok,
       ProviderVisibility.directory(
         directory,
         model_catalog(provider),
         ProviderVisibility.hidden_ids()
       )}
    end
  end

  defp read(principal, tenant_key, fetch, provider) do
    with :ok <- ProviderAuth.tenant_key(tenant_key),
         :ok <- UserAuthorization.authorize_tenant_service_read(principal, tenant_key),
         {:ok, directory} <- fetch.(tenant_key),
         :ok <- validate_directory_tenant(directory, tenant_key) do
      directory =
        if UserAuthorization.authorize_credential_read(principal, tenant_key) == :ok do
          directory
        else
          Map.update!(directory, :bindings, fn bindings ->
            Enum.map(bindings, &EffectiveServiceBindings.without_credential/1)
          end)
        end

      {:ok,
       ProviderVisibility.directory(
         directory,
         model_catalog(provider),
         ProviderVisibility.hidden_ids()
       )}
    end
  end

  defp model_catalog(nil), do: Vxpipe.CallEngine.ModelCatalog.catalog()

  defp model_catalog(provider) do
    Map.new(Vxpipe.CallEngine.ModelCatalog.catalog(), fn {capability, listings} ->
      {capability, Map.take(listings, [provider])}
    end)
  end

  defp wrap_scope({:ok, directory}, _scope), do: {:ok, directory}
  defp wrap_scope(error, _scope), do: error

  defp validate_directory_tenant(%{tenant: %{key: key}}, key), do: :ok

  defp validate_directory_tenant(%{tenant: nil}, _key),
    do: {:error, :service_directory_unavailable}

  defp validate_directory_tenant(_directory, _key), do: {:error, :service_directory_unavailable}
end
