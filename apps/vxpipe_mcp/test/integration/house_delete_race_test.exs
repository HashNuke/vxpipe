defmodule Vxpipe.MCP.HouseDeleteRaceTest do
  use ExUnit.Case, async: false

  alias Vxpipe.MCP.{
    Connection,
    ConnectionKey,
    Connections,
    HouseRuntime,
    RuntimeAuthProvider,
    SessionHTTPFixture,
    SessionLifecycle
  }

  alias Vxpipe.MCP.Test.RuntimeAuthFixture

  @moduletag :integration
  @moduletag :capture_log
  @moduletag timeout: 15_000

  test "suspended GET operation skips DELETE with no late request" do
    {connection, _server} = open_session()
    client = Connection.client(connection)
    integration = Connection.owner(connection)

    worker = get_receiver_pid(connection)
    assert is_pid(worker)

    %{operation: %{server: op_server}} = :sys.get_state(worker)
    assert is_pid(op_server)
    op_ref = Process.monitor(op_server)

    assert {:ok, permission} =
             SessionLifecycle.begin_close(integration, client, self(), now() + 3_000)

    :ok = :sys.suspend(op_server)

    try do
      assert :ok = HouseRuntime.close(client, permission, 300)
      # Cancellation cannot complete while the GET controller is suspended,
      # so DELETE must be skipped safely.
      refute_receive :session_http_delete, 500
      # Stream operation has not reached terminal.
      refute_received {:DOWN, ^op_ref, :process, ^op_server, _}
      assert Process.alive?(op_server)
      # No GET close observed while suspended.
      refute_received {:session_http_closed, :get, _}
    after
      :ok = :sys.resume(op_server)
    end

    # No late DELETE from the skipped cleanup after resume.
    refute_receive :session_http_delete, 200

    assert :ok = Connections.close(connection)
  end

  test "disconnect skips DELETE when the GET controller cannot finish" do
    {connection, _server} = open_session()
    worker = get_receiver_pid(connection)
    %{operation: %{server: controller}} = :sys.get_state(worker)
    :ok = :sys.suspend(controller)

    try do
      assert :ok = GenServer.call(Connection.client(connection), :disconnect)
      refute_received :session_http_delete
    after
      :sys.resume(controller)
      Connections.close(connection)
    end
  end

  test "receiver death stops its watcher while the stream controller is suspended" do
    {connection, _server} = open_session()
    worker = get_receiver_pid(connection)
    %{operation: %{server: controller}, watcher: watcher} = :sys.get_state(worker)
    ref = Process.monitor(watcher)
    :ok = :sys.suspend(controller)

    try do
      Process.exit(worker, :kill)
      assert_receive {:DOWN, ^ref, :process, ^watcher, _}, 500
    after
      :sys.resume(controller)
      Connections.close(connection)
    end
  end

  test "DELETE waits for GET stream terminal" do
    observer = self()
    receiver = :ets.new(:get_receiver, [:set, :protected])

    cleanup = fn ->
      pid = :ets.lookup_element(receiver, :pid, 2)
      ref = Process.monitor(pid)

      receive do
        {:DOWN, ^ref, :process, ^pid, reason} -> send(observer, {:receiver_at_cleanup, reason})
      after
        500 -> send(observer, :receiver_still_running)
      end

      {:ok, %{auth_method: "none", headers: []}}
    end

    {connection, _server} = open_session(cleanup: cleanup)
    client = Connection.client(connection)
    integration = Connection.owner(connection)
    worker = get_receiver_pid(connection)
    ref = Process.monitor(worker)
    :ets.insert(receiver, {:pid, worker})

    assert {:ok, permission} =
             SessionLifecycle.begin_close(integration, client, self(), now() + 3_000)

    assert :ok = HouseRuntime.close(client, permission, 2_000)
    assert_receive {:DOWN, ^ref, :process, ^worker, :normal}, 2_000
    # The cleanup credential is claimed immediately before the DELETE write.
    # The two peer sockets can report their observations in either order.
    assert_received {:receiver_at_cleanup, :noproc}
    assert_receive {:session_http_closed, :get, {:error, :closed}}, 2_000
    assert_receive :session_http_delete, 2_000
    assert :ok = Connections.close(connection)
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
         name: {:via, Registry, {Vxpipe.MCP.ConnectionRegistry, {:retirement_host, make_ref()}}}},
        id: make_ref()
      )

    {:ok, key} =
      ConnectionKey.new(
        scope: :tenant,
        tenant_id: "retirement-fixture",
        integration_id: "delete-race-#{System.unique_integer([:positive])}",
        credential_generation: "1"
      )

    current = {:ok, %{auth_method: "none", headers: []}}

    {:ok, auth} =
      RuntimeAuthProvider.init(%{
        tenant: "retirement-fixture",
        connection_id: key.integration_id,
        generation: 1,
        auth_method: "none",
        endpoint: "https://mcp.example.test/mcp",
        resolver:
          {RuntimeAuthFixture,
           {observer, %{request: current, cleanup: Keyword.get(opts, :cleanup, current)}}}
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

  defp get_receiver_pid(connection) do
    integration = Connection.owner(connection)

    [{transport, _}] =
      Registry.lookup(
        Vxpipe.MCP.ConnectionRegistry,
        {:transport_workers, integration}
      )

    transport
    |> DynamicSupervisor.which_children()
    |> Enum.find_value(fn
      {_id, pid, _type, modules} when is_pid(pid) ->
        if Enum.member?(List.wrap(modules), Vxpipe.MCP.HouseGetWorker), do: pid, else: nil

      _ ->
        nil
    end)
  end

  defp now, do: System.monotonic_time(:millisecond)
end
