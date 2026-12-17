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
       do: Map.take(row, [:id, :tenant, :url, :revision])
     )}
  end

  defp destination(repo, tenant, {:create, url}),
    do: Repositories.call(repo, :create, [tenant, url])

  defp destination(repo, tenant, :verification),
    do: Repositories.call(repo, :verification, [tenant])

  defp destination(repo, tenant, {action, version})
       when action in [:rotate_signing, :retire_signing] and is_integer(version) and version > 0,
       do: Repositories.call(repo, action, [tenant, version])

  defp destination(repo, tenant, {:disable, id}) when is_binary(id) do
    if Regex.match?(
         ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/i,
         id
       ),
       do: disable(repo, tenant, String.downcase(id, :ascii)),
       else: {:error, :invalid_destination}
  end

  defp destination(_, _, _), do: {:error, :invalid_destination}

  defp disable(repo, tenant, id) do
    with :ok <- Repositories.call(repo, :disable, [tenant, id]) do
      Vxpipe.CallEngine.revoke_data_destination(tenant, id)
    end
  end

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
    token = "vxdr_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    route = attempt |> Map.take(@route) |> Map.put(:token_digest, :crypto.hash(:sha256, token))

    with {:ok, repo} <- Repositories.fetch(options, :data_request_repository),
         {:ok, facts} <- Repositories.call(repo, :register, [attempt.binding.destination, route]) do
      {:ok, Map.put(facts, :response_token, token)}
    end
  end

  # The repository checks the active destination on each delivery and
  # returns only signed headers. No private key enters the room.
  def sign(options, pin, id, body, timestamp) do
    with {:ok, repo} <- Repositories.fetch(options, :data_destination_repository),
         {:ok, headers} <- Repositories.call(repo, :sign_delivery, [pin, id, body, timestamp]) do
      {:ok, headers}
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
