defmodule Vxpipe.MCP.ToolOperationTest do
  use ExUnit.Case, async: false

  alias Vxpipe.MCP.{
    Connection,
    ConnectionKey,
    Connections,
    HouseClient,
    RuntimeAuthProvider,
    SessionHTTPFixture,
    SessionLifecycle
  }

  alias Vxpipe.MCP.Test.RuntimeAuthFixture

  @moduletag :integration
  @moduletag :capture_log
  @moduletag timeout: 15_000

  test "concurrent tool calls share one session without a global gate" do
    {connection, _server} = open_session()
    client = Connection.client(connection)

    first =
      Task.async(fn -> HouseClient.call_tool(client, "echo", %{}, 2_000) end)

    second =
      Task.async(fn -> HouseClient.call_tool(client, "echo", %{}, 2_000) end)

    assert {:ok, %{"content" => [%{"text" => session}]}} = Task.await(first, 3_000)
    assert {:ok, %{"content" => [%{"text" => ^session}]}} = Task.await(second, 3_000)
    assert :ok = Connections.close(connection)
  end

  test "abrupt integration loss after submission stays unknown" do
    observer = self()
    {connection, _server} = open_session()
    client = Connection.client(connection)
    integration = Connection.owner(connection)

    task =
      Task.async(fn ->
        send(observer, {:tool_result, HouseClient.call_tool(client, "hold", %{}, 5_000)})
      end)

    assert_receive {:session_http_held, :post, _peer}, 1_000
    Process.exit(integration, :kill)
    assert_receive {:tool_result, {:error, :outcome_unknown}}, 2_000
    refute_received {:tool_result, {:error, :not_submitted}}
    Process.exit(task.pid, :kill)
    assert :ok = Connections.close(connection)
  end

  test "caller cancellation notifies the peer about the held request in the live session" do
    expected = [{"x-tenant", "fixture"}, {"authorization", "Bearer fixture-current"}]
    current = {:ok, %{auth_method: "bearer", headers: [List.last(expected)]}}

    {connection, _server} =
      open_session(
        auth_method: "bearer",
        request: current,
        cleanup: current,
        runtime_options: [headers: [hd(expected)]],
        server_options: [expected_cancel_headers: expected]
      )

    client = Connection.client(connection)
    task = Task.async(fn -> HouseClient.call_tool(client, "hold", %{}, 8_000) end)
    assert_receive {:held_tool_request, session, id}, 2_000
    Task.shutdown(task, :brutal_kill)

    assert_receive {:cancelled_tool_request, ^session, ^id, true}, 2_000
    assert {:ok, _} = HouseClient.call_tool(client, "echo", %{}, 2_000)
    assert :ok = Connections.close(connection)
    assert_receive :session_http_delete
  end

  test "caller death releases the operation owner while House is starting the call" do
    {connection, _server} = open_session()
    client = Connection.client(connection)
    operations = Process.whereis(McpHouse.Client.Operations)
    :ok = :sys.suspend(operations)

    try do
      task =
        Task.async(fn ->
          receive do
            :run -> HouseClient.call_tool(client, "hold", %{}, 8_000)
          end
        end)

      :erlang.trace(task.pid, true, [:send, :set_on_spawn])
      send(task.pid, :run)
      assert_receive {:trace, controller, :send, {:"$gen_call", _, _request}, ^operations}, 1_000

      # At this point the actual upstream Operation.init/1 has requested its
      # network worker and has already monitored the Vxpipe operation owner.
      # The original caller is also monitoring that same Vxpipe owner.
      {:monitors, controller_monitors} = Process.info(controller, :monitors)
      {:monitors, caller_monitors} = Process.info(task.pid, :monitors)

      [owner] =
        for {:process, pid} <- controller_monitors,
            is_pid(pid),
            {:process, pid} in caller_monitors,
            do: pid

      ref = Process.monitor(owner)
      Task.shutdown(task, :brutal_kill)

      assert_receive {:DOWN, ^ref, :process, ^owner, _reason}, 1_200
    after
      :sys.resume(operations)
      Connections.close(connection)
    end
  end

  test "a held POST deadline stays unknown without a retry" do
    {connection, _server} = open_session()
    client = Connection.client(connection)

    assert {:error, :outcome_unknown} = HouseClient.call_tool(client, "hold", %{}, 200)
    assert :ok = Connections.close(connection)
  end

  test "begin_close claims the prepared operation and closes a held POST without killing supervisors" do
    observer = self()
    {connection, _server} = open_session()
    client = Connection.client(connection)
    integration = Connection.owner(connection)
    transport = transport_pid(integration)

    task =
      Task.async(fn ->
        send(observer, {:tool_result, HouseClient.call_tool(client, "hold", %{}, 5_000)})
      end)

    assert_receive {:session_http_held, :post, _peer}, 1_000

    lifecycle = GenServer.whereis(SessionLifecycle.name(integration))
    assert is_pid(lifecycle)
    state = :sys.get_state(lifecycle)

    assert Enum.any?(state.operations, fn {_operation, pending} ->
             is_pid(pending.worker)
           end),
           "prepared lifecycle operation is never claimed"

    started = System.monotonic_time(:millisecond)

    assert {:ok, _permission} =
             SessionLifecycle.begin_close(integration, client, self(), started + 3_000)

    assert_receive {:session_http_closed, :post, _reason}, 400
    assert System.monotonic_time(:millisecond) - started < 400

    assert {_, ^transport, :supervisor, _} =
             List.keyfind(Supervisor.which_children(integration), transport, 1)

    assert is_list(DynamicSupervisor.which_children(transport))

    assert_receive {:tool_result, {:error, :outcome_unknown}}, 2_000
    refute_received {:tool_result, {:error, :not_submitted}}
    Task.await(task, 1_000)
    assert :ok = Connections.close(connection)
  end

  test "clean GET completion during a held POST leaves the POST running" do
    observer = self()
    {connection, _server} = open_session()
    client = Connection.client(connection)
    integration = Connection.owner(connection)

    get_worker = get_receiver_pid(integration)
    assert is_pid(get_worker)

    task =
      Task.async(fn ->
        send(observer, {:tool_result, HouseClient.call_tool(client, "hold", %{}, 5_000)})
      end)

    assert_receive {:session_http_held, :post, _peer}, 1_000

    # Clean standalone GET retirement (405/closed peer) must not cancel POST.
    :ok = GenServer.stop(get_worker, :normal)

    refute_receive {:tool_result, _result}, 300
    refute_received {:session_http_closed, :post, _reason}
    assert Task.yield(task, 0) == nil

    assert :ok = Connections.close(connection)
    assert_receive {:tool_result, {:error, :outcome_unknown}}, 2_000
  end

  test "suspended operation controller still returns near budget" do
    {connection, _server} = open_session()
    client = Connection.client(connection)

    task = Task.async(fn -> HouseClient.call_tool(client, "hold", %{}, 350) end)
    assert_receive {:session_http_held, :post, _peer}, 1_000
    {_owner, controller} = tool_operation_processes(task.pid)
    :ok = :sys.suspend(controller)

    try do
      started = System.monotonic_time(:millisecond)

      case Task.yield(task, 2_000) do
        {:ok, {:error, :outcome_unknown} = result} ->
          elapsed = System.monotonic_time(:millisecond) - started
          assert elapsed < 1_500, "suspended controller hung #{elapsed}ms"
          assert {:error, :outcome_unknown} = result

        {:ok, other} ->
          flunk("expected outcome_unknown near budget, got #{inspect(other)}")

        nil ->
          flunk("suspended controller hung beyond 2_000ms budget")
      end
    after
      :sys.resume(controller)
    end

    Task.shutdown(task, :brutal_kill)
    assert :ok = Connections.close(connection)
  end

  test "caller death releases the operation owner even while its controller is suspended" do
    {connection, _server} = open_session()
    client = Connection.client(connection)
    task = Task.async(fn -> HouseClient.call_tool(client, "hold", %{}, 8_000) end)
    assert_receive {:session_http_held, :post, _peer}, 1_000
    {owner, controller} = tool_operation_processes(task.pid)
    owner_ref = Process.monitor(owner)
    :ok = :sys.suspend(controller)
    {:links, helpers} = Process.info(owner, :links)
    for helper <- helpers, is_pid(helper), do: :erlang.trace(helper, true, [:send, :set_on_spawn])

    try do
      assert {:ok, _} =
               SessionLifecycle.begin_close(
                 Connection.owner(connection),
                 client,
                 self(),
                 System.monotonic_time(:millisecond) + 3_000
               )

      assert_receive {:trace, _, :send, {:"$gen_call", _, :cancel}, ^controller}, 1_000
      Task.shutdown(task, :brutal_kill)
      assert_receive {:DOWN, ^owner_ref, :process, ^owner, _reason}, 500
    after
      :sys.resume(controller)
      Connections.close(connection)
    end
  end

  defp open_session(opts \\ []) do
    observer = self()

    server =
      start_supervised!(
        {SessionHTTPFixture, [owner: observer] ++ Keyword.get(opts, :server_options, [])}
      )

    owner =
      start_supervised!(
        {DynamicSupervisor,
         strategy: :one_for_one,
         name:
           {:via, Registry, {Vxpipe.MCP.ConnectionRegistry, {:tool_operation_host, make_ref()}}}},
        id: make_ref()
      )

    {:ok, key} =
      ConnectionKey.new(
        scope: :tenant,
        tenant_id: "tool-operation-fixture",
        integration_id: "tool-operation-#{System.unique_integer([:positive])}",
        credential_generation: "1"
      )

    current = {:ok, %{auth_method: "none", headers: []}}

    {:ok, auth} =
      RuntimeAuthProvider.init(%{
        tenant: "tool-operation-fixture",
        connection_id: key.integration_id,
        generation: 1,
        auth_method: Keyword.get(opts, :auth_method, "none"),
        endpoint: "https://mcp.example.test/mcp",
        resolver:
          {RuntimeAuthFixture,
           {observer,
            %{
              request: Keyword.get(opts, :request, current),
              cleanup: Keyword.get(opts, :cleanup, current)
            }}}
      })

    {:ok, connection} =
      Connections.open_loopback_test(
        key,
        [endpoint: SessionHTTPFixture.endpoint(server), runtime_authentication: auth],
        owner: owner,
        runtime_options: Keyword.get(opts, :runtime_options, [])
      )

    assert_receive :session_http_initialized, 1_000
    assert_receive {:session_http_held, :get, _}, 1_000
    {connection, server}
  end

  defp transport_pid(integration) do
    [{pid, _}] =
      Registry.lookup(Vxpipe.MCP.ConnectionRegistry, {:transport_workers, integration})

    pid
  end

  defp get_receiver_pid(integration) do
    [{transport, _}] =
      Registry.lookup(Vxpipe.MCP.ConnectionRegistry, {:transport_workers, integration})

    transport
    |> DynamicSupervisor.which_children()
    |> Enum.find_value(fn
      {_id, pid, _type, modules} when is_pid(pid) ->
        if Enum.member?(List.wrap(modules), Vxpipe.MCP.HouseGetWorker), do: pid, else: nil

      _ ->
        nil
    end)
  end

  # Follow only this caller's monitored workers. The upstream controller
  # monitors its owner while the POST is in flight.
  defp tool_operation_processes(caller) do
    {:monitors, monitored} = Process.info(caller, :monitors)

    [pair] =
      for {:process, owner} <- monitored,
          is_pid(owner),
          {:monitored_by, processes} <- [Process.info(owner, :monitored_by)],
          controller <- processes,
          {:dictionary, dict} <- [Process.info(controller, :dictionary)],
          dict[:"$initial_call"] == {McpHouse.Client.Operation, :init, 1},
          do: {owner, controller}

    pair
  end
end
