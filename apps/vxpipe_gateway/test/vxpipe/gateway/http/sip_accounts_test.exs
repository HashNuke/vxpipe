defmodule Vxpipe.Gateway.HTTP.SIPAccountsTest do
  use ExUnit.Case, async: true
  import Plug.Test
  import Plug.Conn
  alias Vxpipe.Gateway.HTTP.Endpoint
  alias Vxpipe.Gateway.HTTP.SIPAccounts

  @tenant "AAAAAAAAAAAAAAAA"

  test "rejects calls-only keys and cross-tenant access before accessing credentials" do
    endpoint =
      Endpoint.init(
        account_management: [
          enabled: true,
          calls_options: [credential_repository: {__MODULE__, self()}]
        ]
      )

    for {key, tenant, status} <- [
          {"calls", @tenant, 403},
          {"admin", "BBBBBBBBBBBBBBBB", 403},
          {"invalid", @tenant, 401}
        ] do
      conn =
        conn(:get, "/api/tenants/#{tenant}/sip-accounts")
        |> put_req_header("authorization", "Bearer " <> key)
        |> Endpoint.call(endpoint)

      assert conn.status == status
    end
  end

  test "returns only public fields and refuses write access without admin" do
    account = %{id: "a", version: 1, name: "Library", password: "discard", ciphertext: "private"}

    assert SIPAccounts.public(account, :registered) == %{
             id: "a",
             version: 1,
             name: "Library",
             status: :registered
           }

    for scope <- [:admin, :calls] do
      key = %Vxpipe.Calls.Principal{
        api_key_id: "test",
        tenant_key: @tenant,
        scopes: MapSet.new([scope])
      }

      assert SIPAccounts.authorize(key, @tenant, "POST") == :ok == (scope == :admin)
    end
  end

  test "only credential writers can replace SIP credentials" do
    user = %Vxpipe.Identity.Principal{
      user_public_id: "member",
      session_public_id: "session",
      account_kind: :member,
      assigned_tenants: %{@tenant => :read_write},
      grants: MapSet.new(["tenant_services.write"]),
      all_tenant_actions: MapSet.new()
    }

    assert SIPAccounts.authorize(user, @tenant, "PUT") != :ok

    assert :ok ==
             SIPAccounts.authorize(
               %{user | grants: MapSet.new(["tenant_api_keys.write"])},
               @tenant,
               "PUT"
             )
  end

  test "a repository outage does not invalidate the user session" do
    endpoint =
      Endpoint.init(
        account_management: [
          enabled: true,
          calls_options: [credential_repository: {__MODULE__, :offline}]
        ]
      )

    response =
      conn(:get, "/api/tenants/#{@tenant}/sip-accounts")
      |> put_req_header("authorization", "Bearer admin")
      |> Endpoint.call(endpoint)

    assert response.status == 503
  end

  test "an authorized listing includes live status and omits the private login" do
    endpoint =
      Endpoint.init(
        account_management: [
          enabled: true,
          calls_options: [
            credential_repository: {__MODULE__, self()},
            telephony_service_repository: {__MODULE__, self()}
          ]
        ]
      )

    response =
      conn(:get, "/api/tenants/#{@tenant}/sip-accounts")
      |> put_req_header("authorization", "Bearer admin")
      |> Endpoint.call(endpoint)

    assert response.status == 200

    assert JSON.decode!(response.resp_body) == %{
             "accounts" => [%{"id" => "id", "status" => "unreachable"}]
           }
  end

  test "an unavailable login gives no details about other tenants" do
    endpoint =
      Endpoint.init(
        account_management: [
          enabled: true,
          calls_options: [
            credential_repository: {__MODULE__, self()},
            telephony_service_repository: {__MODULE__, self()}
          ]
        ]
      )

    response =
      conn(
        :delete,
        "/api/tenants/#{@tenant}/sip-accounts/11111111-1234-4321-8000-000000000001",
        JSON.encode!(%{version: 1})
      )
      |> put_req_header("authorization", "Bearer admin")
      |> put_req_header("content-type", "application/json")
      |> Endpoint.call(endpoint)

    assert response.status == 422

    assert JSON.decode!(response.resp_body) == %{
             "error" => %{"code" => "sip_account_unavailable"}
           }
  end

  def sip_accounts(_owner, {:remove, @tenant, _, _}), do: {:error, :sip_account_unavailable}
  def sip_accounts(_owner, {:list, @tenant}), do: {:ok, [%{id: "id", password: "discard"}]}

  def fetch_api_key_by_digest(:offline, _digest), do: {:error, :repository_unavailable}

  def fetch_api_key_by_digest(_owner, digest) do
    case Enum.find(["calls", "admin"], &(:crypto.hash(:sha256, &1) == digest)) do
      nil ->
        {:error, :not_found}

      key ->
        {:ok,
         %{
           id: "key",
           tenant_key: @tenant,
           scopes: MapSet.new([if(key == "calls", do: :calls, else: :admin)]),
           revoked_at: nil
         }}
    end
  end
end
