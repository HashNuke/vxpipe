defmodule Vxpipe.MCP.HouseConnectionsTest do
  use ExUnit.Case, async: true

  alias Vxpipe.MCP.{
    Connection,
    ConnectionKey,
    Connections,
    Discovery,
    FaultServer,
    HouseClient,
    HouseRuntime,
    Invocation
  }

  alias Vxpipe.MCP.Test.SessionHost

  test "opens, discovers, invokes and retires through supervised owners at real boundary" do
    server = start_supervised!({FaultServer, fault: :remote_error, owner: self()})
    endpoint = FaultServer.endpoint(server)
    host = SessionHost.start!()
    key = key("house-connections")

    assert {:ok, connection} =
             Connections.open_loopback_test(
               key,
               [endpoint: endpoint, limits: [max_response_bytes: 262_144]],
               owner: host,
               runtime: HouseRuntime,
               protocol: HouseClient
             )

    client = Connection.client(connection)

    assert {:ok, %{connection_status: :ready, protocol_version: "2025-11-25"}} =
             HouseRuntime.status(client)

    assert {:ok, catalog} = Discovery.discover(client, protocol: HouseClient)
    assert [%{"name" => "fault_tool"}] = Vxpipe.MCP.Catalog.tools(catalog)

    assert {:error, :remote_error} =
             Invocation.call(client, catalog, "fault_tool", %{}, protocol: HouseClient)

    assert :ok = Connections.close(connection)
    assert FaultServer.request_count("DELETE") == 1
  end

  test "concurrent callers share one supervised session" do
    server = start_supervised!({FaultServer, fault: :remote_error, owner: self()})
    endpoint = FaultServer.endpoint(server)
    host = SessionHost.start!()
    key = key("house-concurrent")

    assert {:ok, connection} =
             Connections.open_loopback_test(
               key,
               [endpoint: endpoint],
               owner: host,
               runtime: HouseRuntime,
               protocol: HouseClient
             )

    client = Connection.client(connection)
    assert {:ok, catalog} = Discovery.discover(client, protocol: HouseClient)

    tasks =
      for _ <- 1..4 do
        Task.async(fn ->
          Invocation.call(client, catalog, "fault_tool", %{}, protocol: HouseClient)
        end)
      end

    results = Enum.map(tasks, &Task.await(&1, 5_000))
    assert Enum.all?(results, &(&1 == {:error, :remote_error}))
    assert :ok = Connections.close(connection)
  end

  defp key(suffix) do
    {:ok, key} =
      ConnectionKey.new(
        scope: :application,
        integration_id: "#{suffix}-#{System.unique_integer([:positive])}",
        credential_generation: "1"
      )

    key
  end
end
