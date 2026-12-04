defmodule Vxpipe.MCP.SessionReconnectTest do
  use ExUnit.Case, async: false

  alias Vxpipe.MCP.{Connection, ConnectionKey, Connections, HouseClient, SessionHTTPFixture}
  alias Vxpipe.MCP.Test.SessionHost

  @moduletag :integration
  @moduletag :capture_log
  @moduletag timeout: 15_000

  test "expired call reinitializes with no replay and subsequent echo uses new session" do
    {connection, _fixture, _host} = open_session(reconnect: true, use_sse: false)
    client = Connection.client(connection)

    assert_receive {:session_http_session, first}, 1_000

    assert {:error, _reason} = HouseClient.call_tool(client, "expire_once", %{}, 2_000)
    assert_receive :observed_expired_call, 1_000
    assert_receive {:session_http_session, replaced}, 2_000
    assert replaced != first
    refute_received :observed_expired_call

    assert {:ok, %{"content" => [%{"text" => ^replaced}]}} =
             HouseClient.call_tool(client, "echo", %{}, 2_000)

    assert :ok = Connections.close(connection)
  end

  test "expired list reinitializes and subsequent echo uses new session" do
    {connection, _fixture, _host} = open_session(reconnect: true, use_sse: false)
    client = Connection.client(connection)

    assert_receive {:session_http_session, first}, 1_000

    assert {:error, :discovery_failed} = HouseClient.list_tools(client, "expire_once", 2_000)
    assert_receive :observed_expired_list, 1_000
    assert_receive {:session_http_session, replaced}, 2_000
    assert replaced != first
    refute_received :observed_expired_list

    assert {:ok, %{"content" => [%{"text" => ^replaced}]}} =
             HouseClient.call_tool(client, "echo", %{}, 2_000)

    assert :ok = Connections.close(connection)
  end

  test "reconnect disabled marks generation unusable with no stale POST" do
    {connection, _fixture, _host} = open_session(reconnect: false, use_sse: false)
    client = Connection.client(connection)

    assert_receive {:session_http_session, first}, 1_000

    assert {:error, _reason} = HouseClient.call_tool(client, "expire_once", %{}, 2_000)
    assert_receive :observed_expired_call, 1_000
    assert_receive {:session_http_post, "expire_once", ^first}, 1_000

    # The expired generation is unusable: no replay and no stale POST.
    assert {:error, :not_submitted} = HouseClient.call_tool(client, "echo", %{}, 2_000)
    refute_received {:session_http_post, "echo", ^first}
    refute_received {:session_http_post_stale, _, _}
    refute_received :observed_expired_call

    assert :ok = Connections.close(connection)
  end

  test "failed handshake allows subsequent recovery without expired ID" do
    {connection, _fixture, _host} =
      open_session(
        reconnect: true,
        use_sse: false,
        server_options: [fail_reconnect_initializes: 1]
      )

    client = Connection.client(connection)

    assert_receive {:session_http_session, first}, 1_000

    assert {:error, _reason} = HouseClient.call_tool(client, "expire_once", %{}, 2_000)
    assert_receive :observed_expired_call, 1_000
    assert_receive {:session_http_init_failed, _}, 2_000
    refute_received {:session_http_session, _other}

    # Independent recovery on the next call never reuses the expired ID.
    assert {:ok, %{"content" => [%{"text" => replaced}]}} =
             HouseClient.call_tool(client, "echo", %{}, 2_000)

    assert replaced != first
    assert_receive {:session_http_session, ^replaced}, 1_000
    refute_received {:session_http_post_stale, _, _}

    assert :ok = Connections.close(connection)
  end

  test "an exhausted reconnect deadline returns while the session is suspended" do
    {connection, _, _} = open_session(reconnect: true, use_sse: false)
    client = Connection.client(connection)
    {:ok, %{generation: generation}} = Vxpipe.MCP.HouseRuntime.get_session(client, 1_000)
    :ok = :sys.suspend(client)

    try do
      task =
        Task.async(fn ->
          Vxpipe.MCP.HouseRuntime.reconnect(
            client,
            generation,
            :post,
            System.monotonic_time(:millisecond) - 1
          )
        end)

      assert {:ok, {:error, :timeout}} = Task.yield(task, 250)
    after
      :ok = :sys.resume(client)
      :ok = Connections.close(connection)
    end
  end

  test "expired generation is never reused after the original budget runs out" do
    {connection, _, _} = open_session(reconnect: true, use_sse: true)
    client = Connection.client(connection)
    assert_receive {:session_http_session, first}, 1_000
    assert_receive {:session_http_held, :get, _}, 1_000
    worker = :sys.get_state(client).get_worker
    %{operation: %{server: controller}} = :sys.get_state(worker)
    :ok = :sys.suspend(controller)

    try do
      assert {:error, _} = HouseClient.call_tool(client, "expire_once", %{}, 350)
      assert_received :observed_expired_call
      refute_received {:session_http_session, _}
    after
      :sys.resume(controller)
      :ok = :sys.resume(worker)
    end

    # The timed-out generation stays unusable: the next call recovers
    # without ever submitting the stale ID again.
    assert {:ok, %{"content" => [%{"text" => replaced}]}} =
             HouseClient.call_tool(client, "echo", %{}, 2_000)

    assert replaced != first
    refute_received {:session_http_post_stale, _, ^first}

    assert :ok = Connections.close(connection)
  end

  test "repeated server IDs still guard concurrent stale signals by generation" do
    {connection, _fixture, _host} =
      open_session(reconnect: true, use_sse: false, server_options: [reuse_session_id: true])

    client = Connection.client(connection)

    assert_receive {:session_http_session, first}, 1_000

    first_caller = Task.async(fn -> HouseClient.call_tool(client, "expire_once", %{}, 2_000) end)
    second_caller = Task.async(fn -> HouseClient.call_tool(client, "expire_once", %{}, 2_000) end)

    assert {:error, _} = Task.await(first_caller, 3_000)
    assert {:error, _} = Task.await(second_caller, 3_000)

    assert_receive :observed_expired_call, 1_000

    receive do
      :observed_expired_call -> :ok
    after
      100 -> :ok
    end

    assert_receive {:session_http_session, ^first}, 2_000
    refute_received {:session_http_session, _second}
    refute_received :observed_expired_call

    assert {:ok, %{"content" => [%{"text" => ^first}]}} =
             HouseClient.call_tool(client, "echo", %{}, 2_000)

    assert :ok = Connections.close(connection)
  end

  test "GET 404 recovers while GET 405 only retires the receiver" do
    {connection, _fixture, _host} =
      open_session(reconnect: true, use_sse: true, server_options: [fail_gets: 1])

    client = Connection.client(connection)

    assert_receive {:session_http_session, first}, 2_000
    assert_receive {:session_http_get_rejected, :injected, _}, 2_000
    assert_receive {:session_http_session, replaced}, 2_000
    assert replaced != first
    assert_receive {:session_http_held, :get, _}, 2_000

    assert {:ok, %{"content" => [%{"text" => ^replaced}]}} =
             HouseClient.call_tool(client, "echo", %{}, 2_000)

    assert :ok = Connections.close(connection)
  end

  test "repeated GET rejections do not loop" do
    {connection, _fixture, _host} =
      open_session(reconnect: true, use_sse: true, server_options: [fail_gets: 5])

    assert_receive {:session_http_session, first}, 2_000
    assert_receive {:session_http_get_rejected, :injected, _}, 2_000
    assert_receive {:session_http_session, second}, 2_000
    assert second != first
    assert_receive {:session_http_get_rejected, :injected, _}, 2_000

    # Throttled: no rapid third handshake from GET alone.
    refute_receive {:session_http_session, _third}, 300

    assert :ok = Connections.close(connection)
  end

  test "GET 405 leaves the session usable with no new handshake" do
    {connection, _fixture, _host} =
      open_session(reconnect: true, use_sse: true, server_options: [get_status: 405])

    client = Connection.client(connection)

    assert_receive {:session_http_session, first}, 1_000
    assert_receive :session_http_get_rejected, 1_000
    refute_received {:session_http_session, _other}

    assert {:ok, %{"content" => [%{"text" => ^first}]}} =
             HouseClient.call_tool(client, "echo", %{}, 2_000)

    refute_received {:session_http_session, _other}
    assert :ok = Connections.close(connection)
  end

  test "stale concurrent reports do not trigger a second handshake" do
    {connection, _fixture, _host} = open_session(reconnect: true, use_sse: false)
    client = Connection.client(connection)

    assert_receive {:session_http_session, first}, 1_000

    first_caller = Task.async(fn -> HouseClient.call_tool(client, "expire_once", %{}, 2_000) end)
    second_caller = Task.async(fn -> HouseClient.call_tool(client, "expire_once", %{}, 2_000) end)

    assert {:error, _} = Task.await(first_caller, 3_000)
    assert {:error, _} = Task.await(second_caller, 3_000)

    # At least one report reached the wire; the loser may have been fenced
    # by the generation gate before its POST.
    assert_receive :observed_expired_call, 1_000

    receive do
      :observed_expired_call -> :ok
    after
      100 -> :ok
    end

    assert_receive {:session_http_session, replaced}, 2_000
    assert replaced != first
    refute_received {:session_http_session, _second}
    refute_received :observed_expired_call

    assert {:ok, %{"content" => [%{"text" => ^replaced}]}} =
             HouseClient.call_tool(client, "echo", %{}, 2_000)

    assert :ok = Connections.close(connection)
  end

  test "expiry closes the already-submitted POST on the old session" do
    {connection, _, _} = open_session(reconnect: true, use_sse: false)
    client = Connection.client(connection)
    assert_receive {:session_http_session, first}, 1_000

    pending = Task.async(fn -> HouseClient.call_tool(client, "hold", %{}, 8_000) end)
    assert_receive {:session_http_held, :post, _}, 1_000
    assert {:error, _} = HouseClient.call_tool(client, "expire_once", %{}, 2_000)
    assert_receive {:session_http_session, next} when next != first, 2_000
    assert_receive {:session_http_closed, :post, {:error, :closed}}, 1_000
    assert {:error, :outcome_unknown} = Task.await(pending, 1_000)
    assert :ok = Connections.close(connection)
  end

  test "a checkout from the expired generation cannot write after a replacement handshake" do
    {connection, _, _} = open_session(reconnect: true, use_sse: false)
    client = Connection.client(connection)
    assert_receive {:session_http_session, first}, 1_000
    assert {:ok, %{base: previous}} = Vxpipe.MCP.HouseRuntime.get_session(client, 1_000)
    assert {:error, _} = HouseClient.call_tool(client, "expire_once", %{}, 2_000)
    assert_receive {:session_http_session, next} when next != first, 2_000

    assert {:error, {:not_submitted, _}} =
             McpHouse.Client.call_tool(previous, "echo", %{},
               timeout: 1_000,
               submission_errors: true
             )

    refute_received {:session_http_post, "echo", ^first}
    assert :ok = Connections.close(connection)
  end

  test "old GET completes before replacement" do
    {connection, _fixture, _host} = open_session(reconnect: true, use_sse: true)
    client = Connection.client(connection)

    assert_receive {:session_http_session, first}, 1_000
    assert_receive :session_http_initialized, 1_000
    assert_receive {:session_http_held, :get, _old_get}, 1_000

    assert {:error, _reason} = HouseClient.call_tool(client, "expire_once", %{}, 2_000)
    assert_receive :observed_expired_call, 1_000
    assert_receive {:session_http_closed, :get, _closed}, 2_000
    assert_receive {:session_http_session, replaced}, 2_000
    assert replaced != first
    assert_receive {:session_http_held, :get, _new_get}, 2_000

    assert {:ok, %{"content" => [%{"text" => ^replaced}]}} =
             HouseClient.call_tool(client, "echo", %{}, 2_000)

    assert :ok = Connections.close(connection)
  end

  test "reconnect waits for the old GET operation to reach a terminal result" do
    {connection, _, _} = open_session(reconnect: true, use_sse: true)
    client = Connection.client(connection)
    assert_receive {:session_http_session, _}, 1_000
    assert_receive {:session_http_held, :get, _}, 1_000
    worker = :sys.get_state(client).get_worker
    %{operation: %{server: controller}} = :sys.get_state(worker)
    :ok = :sys.suspend(controller)

    try do
      assert {:error, _} = HouseClient.call_tool(client, "expire_once", %{}, 350)
      assert_received :observed_expired_call
      refute_received {:session_http_session, _}
    after
      :sys.resume(controller)
      Connections.close(connection)
    end
  end

  test "session checkout and POST share one absolute operation deadline" do
    {connection, _fixture, _host} = open_session(reconnect: true, use_sse: false)
    client = Connection.client(connection)
    owner = self()
    callers = start_supervised!({Task.Supervisor, name: nil})
    :ok = :sys.suspend(client)

    caller =
      Task.Supervisor.async_nolink(callers, fn ->
        started = System.monotonic_time(:millisecond)
        send(owner, :probe_call_started)
        result = HouseClient.call_tool(client, "hold", %{}, 700)
        {result, System.monotonic_time(:millisecond) - started}
      end)

    try do
      assert_receive :probe_call_started, 1_000
      timer = Process.send_after(self(), :resume_session_checkout, 450)
      assert_receive :resume_session_checkout, 1_000
      Process.cancel_timer(timer)
      :ok = :sys.resume(client)
      assert_receive {:session_http_held, :post, _}, 1_000
      {_result, elapsed} = Task.await(caller, 1_500)
      assert elapsed < 900
    after
      :sys.resume(client)
    end
  end

  test "failed checkout maps to not_submitted" do
    {connection, _fixture, _host} = open_session(reconnect: true, use_sse: false)
    client = Connection.client(connection)

    assert_receive {:session_http_session, _first}, 1_000
    :ok = :sys.suspend(client)

    try do
      assert {:error, :not_submitted} = HouseClient.call_tool(client, "echo", %{}, 200)
      refute_received {:session_http_held, :post, _}
    after
      :ok = :sys.resume(client)
    end

    assert :ok = Connections.close(connection)
  end

  test "stateless 404 does not initiate recovery" do
    {connection, _fixture, _host} =
      open_session(reconnect: true, use_sse: false, server_options: [session: false])

    client = Connection.client(connection)

    assert {:ok, %{generation: gen0}} = Vxpipe.MCP.HouseRuntime.get_session(client, 1_000)

    assert {:error, _reason} = HouseClient.call_tool(client, "expire_once", %{}, 2_000)
    assert_receive :observed_expired_call, 1_000

    assert {:ok, %{generation: gen1}} = Vxpipe.MCP.HouseRuntime.get_session(client, 1_000)
    assert gen1 == gen0
    refute_received {:session_http_session, _}

    assert :ok = Connections.close(connection)
  end

  test "disabled reconnect status does not publish expired client as ready" do
    {connection, fixture, host} = open_session(reconnect: false, use_sse: false)
    client = Connection.client(connection)
    key = Connection.key(connection)
    endpoint = SessionHTTPFixture.endpoint(fixture)

    assert_receive {:session_http_session, _first}, 1_000

    assert {:ok, ^connection} =
             Connections.open_loopback_test(
               key,
               [endpoint: endpoint, use_sse: false, reconnect: false],
               owner: host
             )

    assert {:error, _reason} = HouseClient.call_tool(client, "expire_once", %{}, 2_000)
    assert_receive :observed_expired_call, 1_000

    assert {:error, _reason} =
             Connections.open_loopback_test(
               key,
               [endpoint: endpoint, use_sse: false, reconnect: false],
               owner: host
             )

    assert :ok = Connections.close(connection)
  end

  test "explicit disconnect prevents future POSTs including held checkout" do
    {connection, _fixture, _host} = open_session(reconnect: true, use_sse: false)
    client = Connection.client(connection)

    assert_receive {:session_http_session, first}, 1_000
    assert {:ok, %{base: previous}} = Vxpipe.MCP.HouseRuntime.get_session(client, 1_000)

    :ok = GenServer.call(client, :disconnect)

    assert {:error, :not_submitted} = HouseClient.call_tool(client, "echo", %{}, 1_000)
    refute_received {:session_http_post, "echo", ^first}
    refute_received {:session_http_post_stale, _, _}

    assert {:error, {:not_submitted, _}} =
             McpHouse.Client.call_tool(previous, "echo", %{},
               timeout: 1_000,
               submission_errors: true
             )

    refute_received {:session_http_post, "echo", ^first}

    assert :ok = Connections.close(connection)
  end

  test "second fresh 404 after failed recovery also expires generation" do
    {connection, _fixture, _host} =
      open_session(
        reconnect: true,
        use_sse: false,
        server_options: [fail_reconnect_initializes: 1]
      )

    client = Connection.client(connection)

    assert_receive {:session_http_session, first}, 1_000

    assert {:error, _reason} = HouseClient.call_tool(client, "expire_once", %{}, 2_000)
    assert_receive :observed_expired_call, 1_000
    assert_receive {:session_http_init_failed, _}, 2_000

    assert {:error, _reason} = HouseClient.call_tool(client, "expire_once", %{}, 2_000)
    assert_receive :observed_expired_call, 1_000
    assert_receive {:session_http_session, second}, 2_000
    assert second != first

    assert {:ok, %{"content" => [%{"text" => third}]}} =
             HouseClient.call_tool(client, "echo", %{}, 2_000)

    assert third != second
    assert third != first
    refute_received {:session_http_post_stale, _, _}

    assert :ok = Connections.close(connection)
  end

  defp open_session(opts) do
    observer = self()

    fixture =
      start_supervised!(
        {SessionHTTPFixture, [owner: observer] ++ Keyword.get(opts, :server_options, [])}
      )

    host = SessionHost.start!()

    {:ok, key} =
      ConnectionKey.new(
        scope: :application,
        integration_id: "reconnect-#{System.unique_integer([:positive])}",
        credential_generation: "revision"
      )

    {:ok, connection} =
      Connections.open_loopback_test(
        key,
        [
          endpoint: SessionHTTPFixture.endpoint(fixture),
          use_sse: Keyword.get(opts, :use_sse, true),
          reconnect: Keyword.get(opts, :reconnect, true)
        ],
        owner: host
      )

    {connection, fixture, host}
  end
end
