defmodule Vxpipe.Calls.VariablePatches do
  @moduledoc "Authenticates machine writers and targets the existing verified call incarnation."
  alias Vxpipe.Calls.{ApiKeyAuthentication, PreparedCall, Principal, ProviderAuth, Repositories}

  @uuid ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/

  def patch(token, tenant, call_id, body, key, live, options) do
    with :ok <- ProviderAuth.tenant_key(tenant),
         {:ok, actor} <- authenticate(token, tenant, options),
         {:ok, id, fields} <- command(actor, body, key),
         {:ok, call} <- fetch_call(tenant, call_id, options),
         {:ok, scope} <- authorize(actor, call, options),
         :ok <- active(call) do
      principal =
        Map.merge(scope, %{
          tenant_id: tenant,
          call_id: call.id,
          room_id: call.room_id,
          incarnation_id: call.incarnation_id,
          live: live === true
        })

      writer = Keyword.get(options, :variable_writer, Vxpipe.CallEngine)
      writer.patch_variables(principal, id, fields)
    else
      {:error, :invalid_tenant_key} ->
        {:error, :not_found}

      {:error, reason}
      when reason in [:unauthorized, :forbidden, :expired, :invalid_patch, :not_found] ->
        {:error, reason}

      _ ->
        {:error, :unavailable}
    end
  rescue
    _ -> {:error, :unavailable}
  catch
    _, _ -> {:error, :unavailable}
  end

  defp authenticate("vxd_" <> _ = token, tenant, options) do
    with {:ok, repo} <- Repositories.fetch(options, :data_destination_repository),
         {:ok, %{tenant: ^tenant} = destination} <-
           Repositories.call(repo, :authenticate, [tenant, token]) do
      {:ok, {:data_request, destination}}
    else
      {:error, :unauthorized} -> {:error, :unauthorized}
      _ -> {:error, :unavailable}
    end
  end

  defp authenticate(token, tenant, options) do
    case ApiKeyAuthentication.authenticate(token, options) do
      {:ok, %Principal{tenant_key: ^tenant, scopes: scopes, api_key_id: key}} ->
        if MapSet.member?(scopes, :calls), do: {:ok, {:api, key}}, else: {:error, :forbidden}

      {:ok, _} ->
        {:error, :forbidden}

      {:error, :invalid_api_key} ->
        {:error, :unauthorized}

      _ ->
        {:error, :unavailable}
    end
  end

  defp command({:data_request, _}, %{"request_id" => id, "variables" => values} = body, key)
       when map_size(body) == 2 and is_binary(id) and is_map(values) and
              (is_nil(key) or key == id) do
    if Regex.match?(@uuid, id), do: {:ok, id, values}, else: {:error, :invalid_patch}
  end

  defp command({:api, _}, %{"variables" => values} = body, key)
       when map_size(body) == 1 and is_map(values) and is_binary(key) do
    if Regex.match?(~r/\A[!-~]{1,256}\z/, key),
      do: {:ok, key, values},
      else: {:error, :invalid_patch}
  end

  defp command(_, _, _), do: {:error, :invalid_patch}

  defp fetch_call(tenant, id, options) do
    with true <- is_binary(id) and Regex.match?(@uuid, id),
         {:ok, repo} <- Repositories.fetch(options, :call_repository),
         {:ok, %PreparedCall{tenant_key: ^tenant, id: ^id}} = found <-
           Repositories.call(repo, :fetch_call, [tenant, id]) do
      found
    else
      {:error, :not_found} -> {:error, :not_found}
      {:ok, _} -> {:error, :not_found}
      false -> {:error, :not_found}
      _ -> {:error, :unavailable}
    end
  end

  defp authorize({:data_request, destination}, call, _) do
    if Enum.any?(call.plan.data_requests, fn {_, binding} ->
         binding.destination === destination
       end),
       do: {:ok, %{source: :data_request, destination: destination}},
       else: {:error, :not_found}
  end

  defp authorize({:api, key}, call, options) do
    with {:ok, repo} <- Repositories.fetch(options, :variable_grant_repository),
         {:ok, scope} when is_map(scope) and map_size(scope) > 0 <-
           Repositories.call(repo, :fetch, [call.tenant_key, key, call.flow_id]) do
      {:ok, %{source: :api, principal_id: key, outputs: scope}}
    else
      {:ok, _} -> {:error, :forbidden}
      error -> error
    end
  end

  defp active(call) do
    status(
      call.state,
      not is_nil(call.hangup_requested_at) or not is_nil(call.ended_at),
      call.incarnation_binding_verified and is_binary(call.incarnation_id) and
        call.incarnation_id != "" and is_binary(call.room_id) and call.room_id != ""
    )
  end

  @doc false
  def status(_, true, _), do: {:error, :expired}
  def status(:running, false, true), do: :ok
  def status(state, _, _) when state in [:ended, :failed], do: {:error, :expired}
  def status(_, _, _), do: {:error, :unavailable}
end
