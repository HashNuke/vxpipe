defmodule Vxpipe.Calls.DataDestinations do
  @moduledoc "Tenant administration of destinations and scopes, plus runtime revalidation of pins."
  alias Vxpipe.Calls.{
    ApiKeyAccess,
    InstallationOperator,
    Principal,
    ProviderAuth,
    Repositories,
    UserAuthorization
  }

  alias Vxpipe.Identity.Principal, as: UserPrincipal

  def manage(actor, tenant, action, options \\ []) do
    with :ok <- ProviderAuth.tenant_key(tenant),
         :ok <- authorize(actor, tenant, action) do
      perform(tenant, action, options)
    else
      _ -> {:error, :forbidden}
    end
  end

  defp authorize(%UserPrincipal{} = actor, tenant, {:grants, _}),
    do: ApiKeyAccess.authorize_create(actor, "calls", tenant)

  defp authorize(%UserPrincipal{} = actor, tenant, {:grant, _, _, _}),
    do: ApiKeyAccess.authorize_create(actor, "calls", tenant)

  defp authorize(%UserPrincipal{} = actor, tenant, _),
    do: UserAuthorization.authorize_tenant(actor, "tenant_services.write", tenant)

  defp authorize(%Principal{tenant_key: tenant, scopes: scopes}, tenant, _) do
    if MapSet.member?(scopes, :admin), do: :ok, else: {:error, :forbidden}
  end

  defp authorize(
         %InstallationOperator{grant: :installation_operator, credential_kind: :platform_api_key},
         _,
         _
       ),
       do: :ok

  defp authorize(_, _, _), do: {:error, :forbidden}

  defp perform(tenant, {:grants, key}, options) do
    with {:ok, repo} <- Repositories.fetch(options, :variable_grant_repository),
         do: Repositories.call(repo, :list, [tenant, key])
  end

  defp perform(tenant, {:grant, key, flow, fields}, options) do
    with {:ok, repo} <- Repositories.fetch(options, :variable_grant_repository),
         do: Repositories.call(repo, :replace, [tenant, key, flow, fields])
  end

  defp perform(tenant, action, options) do
    with {:ok, repo} <- Repositories.fetch(options, :data_destination_repository),
         do: destination(repo, tenant, action)
  end

  defp destination(repo, tenant, :list) do
    rows = Repositories.call(repo, :list, [tenant])

    {:ok,
     for(
       %{tenant: ^tenant} = row <- rows,
       do: Map.take(row, [:id, :tenant, :url, :fields, :revision])
     )}
  end

  defp destination(repo, tenant, {:create, url, fields}),
    do: Repositories.call(repo, :create, [tenant, url, fields])

  defp destination(repo, tenant, {action, id})
       when action in [:rotate, :retire_previous, :disable] and is_binary(id) do
    if Regex.match?(
         ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/i,
         id
       ),
       do: change(repo, tenant, action, String.downcase(id, :ascii)),
       else: {:error, :invalid_destination}
  end

  defp destination(_, _, _), do: {:error, :invalid_destination}

  defp change(repo, tenant, :disable, id) do
    with :ok <- Repositories.call(repo, :disable, [tenant, id]) do
      Vxpipe.CallEngine.revoke_data_destination(tenant, id)
    end
  end

  defp change(repo, tenant, action, id), do: Repositories.call(repo, action, [tenant, id])

  @route [
    :id,
    :tenant_id,
    :call_id,
    :room_id,
    :incarnation_id,
    :participant_key,
    :participant_id,
    :activation_id,
    :requested_at,
    :expires_at
  ]

  def register(options, attempt) do
    with {:ok, repo} <- Repositories.fetch(options, :data_request_repository) do
      Repositories.call(repo, :register, [attempt.binding.destination, Map.take(attempt, @route)])
    end
  end

  # Fetch the current key set for every delivery. Persistence matches
  # the complete active destination pin before decrypting anything.
  def sign(options, pin, id, body, timestamp) do
    with {:ok, repo} <- Repositories.fetch(options, :data_destination_repository),
         {:ok, keys} <- Repositories.call(repo, :signing_keys, [pin]) do
      Vxpipe.Calls.DataRequestSignature.headers(id, body, keys, timestamp)
    else
      {:error, :not_found} -> {:error, :revoked}
      _ -> {:error, :unavailable}
    end
  end

  def record(options, destination, digest, receipt) do
    with {:ok, repo} <- Repositories.fetch(options, :data_request_repository) do
      Repositories.call(repo, :record, [destination, digest, receipt])
    end
  end

  def check(options, pin) do
    with {:ok, repo} <- Repositories.fetch(options, :data_destination_repository) do
      current(Repositories.call(repo, :resolve, [pin.tenant, pin.url]), pin)
    end
  end

  @doc false
  def current({:ok, pin}, pin), do: :ok
  def current({:ok, _}, _), do: {:error, :revoked}
  def current({:error, :not_found}, _), do: {:error, :revoked}
  def current(_, _), do: {:error, :unavailable}
end
