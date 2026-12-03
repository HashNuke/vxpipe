defmodule Vxpipe.MCP.HouseClientTest do
  use ExUnit.Case, async: true

  alias Vxpipe.MCP.{FaultServer, HouseClient, HouseRuntime}

  test "a caller can use the session a concurrent caller already recovered" do
    server = start_supervised!({FaultServer, fault: :remote_error, owner: self()})
    session = start_supervised!({HouseRuntime, [endpoint: FaultServer.endpoint(server)]})
    assert {:ok, checkout} = HouseRuntime.get_session(session, 1_000)
    coordinator = self()
    caller = Task.async(fn -> HouseClient.list_tools(coordinator, nil, 2_000) end)

    assert_receive {:"$gen_call", first, :get_session}
    GenServer.reply(first, {:error, {:session_expired, 0}})
    assert_receive {:"$gen_call", recovery, {:reconnect, 0, :post, _deadline}}
    GenServer.reply(recovery, {:error, :stale})
    assert_receive {:"$gen_call", fresh, :get_session}
    GenServer.reply(fresh, {:ok, %{checkout | generation: 1}})

    assert {:ok, %{"tools" => [%{"name" => "fault_tool"}]}} = Task.await(caller)
  end

  test "discovers tools and classifies outcomes through House adapter at real network boundary" do
    server = start_supervised!({FaultServer, fault: :remote_error, owner: self()})
    endpoint = FaultServer.endpoint(server)

    session =
      start_supervised!(
        {HouseRuntime,
         [
           endpoint: endpoint,
           name: {:via, Registry, {Vxpipe.MCP.ConnectionRegistry, {__MODULE__, make_ref()}}}
         ]}
      )

    assert {:ok, %{connection_status: :ready, protocol_version: "2025-11-25"}} =
             HouseRuntime.status(session)

    assert {:ok, %{"tools" => [%{"name" => "fault_tool"}]}} =
             HouseClient.list_tools(session, nil, 5_000)

    assert {:error, :remote_error} = HouseClient.call_tool(session, "fault_tool", %{}, 5_000)

    assert :ok = HouseRuntime.close(session, make_ref(), 1_000)
    assert FaultServer.request_count("DELETE") == 1
  end
end
