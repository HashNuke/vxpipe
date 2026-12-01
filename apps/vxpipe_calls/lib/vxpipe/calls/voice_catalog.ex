defmodule Vxpipe.Calls.VoiceCatalog do
  @moduledoc "Tenant-authorized voice discovery using the call spec's effective credential binding."
  alias Vxpipe.CallEngine.VoiceCatalog, as: Catalog

  alias Vxpipe.Calls.{
    CallSpecAuthorization,
    CallSpecCredentials,
    EffectiveServiceBindings,
    Principal,
    UserAuthorization
  }

  alias Vxpipe.Identity.Principal, as: UserPrincipal

  def request(authority, tenant, scope, operation, query, options \\ []) do
    with :ok <- CallSpecAuthorization.authorize(authority, :read, tenant),
         :ok <- Catalog.validate(scope, operation),
         {:ok, payload} <- credential(authority, tenant, scope, options) do
      dispatch(tenant, scope, operation, query, payload, options)
    end
  rescue
    _ -> {:error, :voice_catalog_unavailable}
  catch
    _, _ -> {:error, :voice_catalog_unavailable}
  end

  defp credential(_authority, tenant, %{provider: "morse"}, options) do
    with {:ok, _} <- EffectiveServiceBindings.list(tenant, options), do: {:ok, %{}}
  end

  defp credential(authority, tenant, scope, options) do
    options =
      if tenant_only?(authority),
        do: Keyword.put(options, :service_authoring_owner, {:tenant, tenant}),
        else: Keyword.delete(options, :service_authoring_owner)

    selection = Map.put_new(scope, :credential_name, "default")

    with {:ok, resolved} <- CallSpecCredentials.resolve(tenant, selection, options),
         do: {:ok, resolved}
  end

  defp tenant_only?(%Principal{}), do: true

  defp tenant_only?(%UserPrincipal{} = principal),
    do: not UserAuthorization.platform_authoring_allowed?(principal)

  defp tenant_only?(_), do: false

  defp dispatch(tenant, scope, operation, query, resolved, options) do
    payload =
      case resolved do
        %{payload: payload} -> payload
        _ -> %{}
      end

    live = fn op, params -> perform(op, scope, params, payload, options) end

    repo =
      Keyword.get(
        options,
        :provider_catalog_repository,
        Vxpipe.AgentRuntime.ModelCatalog.repository()
      )

    scheduler =
      Keyword.get(
        options,
        :voice_catalog_scheduler,
        Application.get_env(:vxpipe_calls, :voice_catalog_scheduler)
      )

    with {_, _} <- repo,
         true <- not is_nil(scheduler),
         {:cached, policy} <- Catalog.Snapshot.policy(scope.provider),
         false <- match?({:preview, _}, operation) do
      {key, identity} =
        case policy do
          :public ->
            {"voices:public:" <> scope.provider, :public}

          :credential ->
            {"voices:cred:" <> resolved.credential.id,
             {tenant, resolved.credential.id, resolved.credential.version}}
        end

      Vxpipe.Calls.CachedVoices.request(
        repo,
        scope,
        key,
        identity,
        operation,
        query,
        &scheduler.enqueue/1,
        live
      )
    else
      _ -> live.(operation, query)
    end
  end

  defp perform(:describe, scope, _, _, _), do: Catalog.describe(scope)

  defp perform(:list, scope, query, payload, options),
    do: Catalog.list(scope, query, payload, options)

  defp perform({:preview, id}, scope, _, payload, options),
    do: Catalog.preview(scope, id, payload, options)

  defp perform({:get, id}, scope, _, payload, options),
    do: Catalog.get(scope, id, payload, options)

  defp perform(_, _, _, _, _), do: {:error, :invalid_voice_query}
end
