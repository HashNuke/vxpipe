defmodule Vxpipe.Gateway.HTTP.SIPAccounts do
  @moduledoc "Tenant-owned SIP registrations for authenticated operators and full API keys."
  import Plug.Conn
  alias Vxpipe.Calls
  alias Vxpipe.Calls.{InstallationOperator, Principal, UserAuthorization}
  alias Vxpipe.Gateway.HTTP.ProductAuthentication
  alias Vxpipe.Gateway.Telephony.SIP.Asterisk

  def route(conn, %{enabled: false}, _, _), do: send_resp(conn, 404, "not found")

  def route(conn, options, tenant, segments) do
    auth = fn key -> Calls.authenticate_api_key(key, options.calls_options) end

    with {:ok, conn, actor} <-
           ProductAuthentication.authenticate(conn, options.browser_auth, auth) do
      case authorize(actor, tenant, conn.method) do
        :ok -> perform(conn, tenant, segments, options.calls_options)
        _ -> error(conn, 403, :forbidden)
      end
    else
      {:halt, conn} -> conn
      {:error, :invalid_api_key} -> error(conn, 401, :invalid_api_key)
      _ -> error(conn, 503, :sip_accounts_unavailable)
    end
  end

  @doc false
  def tenant_allowed?(same, admin), do: same and admin

  def authorize(%Principal{tenant_key: owner, scopes: scopes}, tenant, _) do
    if tenant_allowed?(tenant == owner, MapSet.member?(scopes, :admin)), do: :ok, else: :forbidden
  end

  def authorize(
        %InstallationOperator{grant: :installation_operator, credential_kind: :platform_api_key},
        _,
        _
      ),
      do: :ok

  def authorize(%Vxpipe.Identity.Principal{} = user, tenant, "GET"),
    do: UserAuthorization.authorize_tenant_service_read(user, tenant)

  def authorize(%Vxpipe.Identity.Principal{} = user, tenant, _),
    do: UserAuthorization.authorize_credential_write(user, tenant)

  def authorize(_, _, _), do: :forbidden

  defp perform(%{method: "GET"} = conn, tenant, [], options) do
    case Calls.SIPAccounts.list(tenant, options) do
      {:ok, rows} -> json(conn, 200, %{accounts: Enum.map(rows, &present(tenant, &1))})
      result -> failure(conn, result)
    end
  end

  defp perform(%{method: "POST", body_params: body} = conn, tenant, [], options)
       when is_map(body) and not is_map_key(body, "id") do
    save(conn, tenant, body, options, 201)
  end

  defp perform(
         %{method: "PUT", body_params: %{"version" => version} = body} = conn,
         tenant,
         [id],
         options
       )
       when is_integer(version) and not is_map_key(body, "id") do
    save(conn, tenant, Map.put(body, "id", id), options, 200)
  end

  defp perform(
         %{method: "DELETE", body_params: %{"version" => version}} = conn,
         tenant,
         [id],
         options
       )
       when is_integer(version) do
    case Calls.SIPAccounts.remove(tenant, id, version, options) do
      :ok ->
        Asterisk.Directory.refresh()
        send_resp(conn, 204, "")

      result ->
        failure(conn, result)
    end
  end

  defp perform(conn, _, _, _), do: error(conn, 422, :invalid_sip_account)

  defp save(conn, tenant, body, options, status) do
    opts = Keyword.put(options, :sip_server_allowed?, &Asterisk.allowed?/2)

    case Calls.SIPAccounts.save(tenant, body, opts) do
      {:ok, account} ->
        Asterisk.Directory.refresh()
        json(conn, status, %{account: public(account, :registering)})

      result ->
        failure(conn, result)
    end
  end

  defp present(tenant, account),
    do: public(account, Asterisk.registration_status(tenant, account.id))

  @doc false
  def public(account, status) do
    account
    |> Map.take(~w(id version name server port username auth extension service flows)a)
    |> Map.put(:status, status)
  end

  defp failure(conn, {:error, reason})
       when reason in [:sip_account_in_use, :sip_account_conflict], do: error(conn, 409, reason)

  defp failure(conn, {:error, :sip_account_not_found}),
    do: error(conn, 404, :sip_account_not_found)

  defp failure(conn, {:error, reason})
       when reason in [:invalid_sip_account, :sip_server_not_allowed, :sip_account_unavailable],
       do: error(conn, 422, reason)

  defp failure(conn, _), do: error(conn, 503, :sip_accounts_unavailable)
  defp error(conn, status, reason), do: json(conn, status, %{error: %{code: reason}})

  defp json(conn, status, data) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type("application/json")
    |> send_resp(status, JSON.encode!(data))
  end
end
