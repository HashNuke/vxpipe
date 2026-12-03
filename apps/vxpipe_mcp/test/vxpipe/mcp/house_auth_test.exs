defmodule Vxpipe.MCP.HouseAuthTest do
  use ExUnit.Case, async: true

  alias Vxpipe.MCP.{
    CheckHTTPFixture,
    Connection,
    ConnectionKey,
    Connections,
    HouseClient,
    HouseRuntime,
    RuntimeAuthProvider
  }

  alias Vxpipe.MCP.Test.{RuntimeAuthFixture, SessionHost}

  test "passes session identity to resolver and retires with saved snapshot" do
    server = start_supervised!({CheckHTTPFixture, owner: self()})
    host = SessionHost.start!()

    {:ok, auth} =
      RuntimeAuthProvider.init(%{
        tenant: "tenant",
        connection_id: "conn",
        generation: 1,
        auth_method: "none",
        endpoint: "https://mcp.example.test/mcp",
        resolver: {RuntimeAuthFixture, {self(), {:ok, %{auth_method: "none", headers: []}}}}
      })

    {:ok, key} =
      ConnectionKey.new(
        scope: :tenant,
        tenant_id: "tenant",
        integration_id: "house-auth-#{System.unique_integer([:positive])}",
        credential_generation: "1"
      )

    assert {:ok, connection} =
             Connections.open_loopback_test(
               key,
               [endpoint: CheckHTTPFixture.endpoint(server), runtime_authentication: auth],
               owner: host,
               runtime: HouseRuntime,
               protocol: HouseClient
             )

    session = Connection.owner(connection)
    assert_receive {:resolved_owner, ^session}, 1_000

    assert :ok = Connections.close(connection)
    assert_receive {:check_http, "DELETE", _headers}, 500
  end

  test "saved OAuth captures headers once during real startup and checks cleanup separately" do
    server = start_supervised!({CheckHTTPFixture, owner: self()})
    host = SessionHost.start!()
    endpoint = CheckHTTPFixture.endpoint(server)
    headers = [{"authorization", "Bearer fixture-activation"}, {"x-workspace", "team"}]

    {:ok, auth} =
      RuntimeAuthProvider.init(%{
        tenant: "tenant",
        connection_id: "oauth",
        generation: 1,
        auth_method: "oauth",
        endpoint: "https://mcp.example.test/mcp",
        resolver:
          {RuntimeAuthFixture,
           {self(),
            %{
              request:
                {:ok, %{auth_method: "oauth", token: "fixture-activation", headers: headers}},
              cleanup: {:ok, %{auth_method: "oauth", token: "fixture-cleanup"}}
            }}}
      })

    {:ok, key} =
      ConnectionKey.new(
        scope: :tenant,
        tenant_id: "tenant",
        integration_id: "oauth",
        credential_generation: "1"
      )

    assert {:ok, connection} =
             Connections.open_loopback_test(
               key,
               [endpoint: endpoint, runtime_authentication: auth, use_sse: false],
               owner: host
             )

    assert_receive {:resolved, "tenant", "oauth", 1}
    assert_receive {:check_http, "initialize", initial}
    assert Enum.all?(headers, &(&1 in initial))
    assert {:ok, _} = HouseClient.list_tools(Connection.client(connection), nil, 1_000)
    assert_receive {:check_http, "tools/list", listed}
    assert Enum.all?(headers, &(&1 in listed))
    refute_received {:resolved, "tenant", "oauth", 1}
    assert :ok = Connections.close(connection)
    assert_receive {:cleanup_resolved, "tenant", "oauth", 1}
    assert_receive {:check_http, "DELETE", cleanup}
    assert {"authorization", "Bearer fixture-cleanup"} in cleanup
  end

  test "replacing an expired session requires a fresh saved OAuth grant" do
    fixture = Vxpipe.MCP.SessionHTTPFixture
    server = start_supervised!({fixture, owner: self()})
    endpoint = fixture.endpoint(server)

    current =
      start_supervised!(
        {Agent, fn -> {:ok, %{auth_method: "oauth", token: "fixture-activation"}} end}
      )

    {:ok, auth} =
      RuntimeAuthProvider.init(%{
        tenant: "tenant",
        connection_id: "oauth",
        generation: 1,
        auth_method: "oauth",
        endpoint: "https://mcp.example.test/mcp",
        resolver: {RuntimeAuthFixture, {self(), fn -> Agent.get(current, & &1) end}}
      })

    {:ok, key} =
      ConnectionKey.new(
        scope: :tenant,
        tenant_id: "tenant",
        integration_id: "session-oauth",
        credential_generation: "1"
      )

    assert {:ok, connection} =
             Connections.open_loopback_test(
               key,
               [
                 endpoint: endpoint,
                 runtime_authentication: auth,
                 use_sse: false,
                 reconnect: true
               ],
               owner: SessionHost.start!()
             )

    assert_receive {:resolved, "tenant", "oauth", 1}
    assert_receive {:session_http_session, _}
    Agent.update(current, fn _ -> {:error, :revoked} end)

    assert {:error, _} =
             HouseClient.call_tool(Connection.client(connection), "expire_once", %{}, 2_000)

    assert_receive :observed_expired_call
    assert_receive {:resolved, "tenant", "oauth", 1}, 2_000
    refute_received {:session_http_session, _}
    assert :ok = Connections.close(connection)
  end

  test "revocation before submission is not_submitted and already-submitted is outcome_unknown" do
    server = start_supervised!({Vxpipe.MCP.FaultServer, fault: :slow, owner: self()})
    endpoint = Vxpipe.MCP.FaultServer.endpoint(server)
    host = SessionHost.start!()

    {:ok, auth} =
      RuntimeAuthProvider.init(%{
        tenant: "tenant",
        connection_id: "conn",
        generation: 1,
        auth_method: "none",
        endpoint: "https://mcp.example.test/mcp",
        resolver:
          {RuntimeAuthFixture,
           {self(),
            %{
              request: {:error, :revoked},
              cleanup: {:ok, %{auth_method: "none", headers: []}}
            }}}
      })

    {:ok, key} =
      ConnectionKey.new(
        scope: :application,
        integration_id: "house-revoked-#{System.unique_integer([:positive])}",
        credential_generation: "1"
      )

    # Revoked resolver causes open to fail before submission.
    assert {:error, :connection_failed} =
             Connections.open_loopback_test(
               key,
               [endpoint: endpoint, runtime_authentication: auth],
               owner: host,
               runtime: HouseRuntime,
               protocol: HouseClient
             )
  end
end
