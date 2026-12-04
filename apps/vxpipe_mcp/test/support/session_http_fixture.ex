defmodule Vxpipe.MCP.SessionHTTPFixture do
  @moduledoc false
  @behaviour Plug

  import Plug.Conn

  def child_spec(options) do
    table = :ets.new(:session_http_expired, [:set, :public])
    options = Keyword.put_new(options, :expiry_table, table)

    case Keyword.get(options, :fail_initializes) do
      n when is_integer(n) and n > 0 -> :ets.insert(table, {:fail_initializes, n})
      _ -> :ok
    end

    case Keyword.get(options, :fail_gets) do
      n when is_integer(n) and n > 0 -> :ets.insert(table, {:fail_gets, n})
      _ -> :ok
    end

    case Keyword.get(options, :fail_reconnect_initializes) do
      n when is_integer(n) and n > 0 -> :ets.insert(table, {:fail_reconnect_initializes, n})
      _ -> :ok
    end

    Supervisor.child_spec(
      {Bandit, plug: {__MODULE__, options}, ip: {127, 0, 0, 1}, port: 0, startup_log: false},
      id: {__MODULE__, make_ref()}
    )
  end

  def endpoint(server) do
    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    "http://127.0.0.1:#{port}/mcp"
  end

  def localhost_endpoint(server) do
    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    "http://localhost:#{port}/mcp"
  end

  def init(options), do: Map.new(options)

  def call(%{method: "POST"} = conn, owner) do
    {:ok, body, conn} = read_body(conn)
    respond(conn, JSON.decode!(body), owner)
  end

  def call(%{method: "GET"} = conn, %{get_status: 405, owner: owner} = fixture) do
    session_id = session_header(conn)
    _ = fixture
    send(owner, {:session_http_get, session_id})

    if expired?(fixture, session_id) do
      send(owner, {:session_http_get_rejected, :expired, session_id})
      send_resp(conn, 404, "")
    else
      send(owner, :session_http_get_rejected)
      send_resp(conn, 405, "")
    end
  end

  def call(%{method: "GET"} = conn, %{owner: owner} = fixture) do
    session_id = session_header(conn)
    send(owner, {:session_http_get, session_id})

    cond do
      expired?(fixture, session_id) ->
        send(owner, {:session_http_get_rejected, :expired, session_id})
        send_resp(conn, 404, "")

      take_fail_get(fixture) ->
        send(owner, {:session_http_get_rejected, :injected, session_id})
        send_resp(conn, 404, "")

      true ->
        conn = conn |> put_resp_content_type("text/event-stream") |> send_chunked(200)
        {:ok, conn} = chunk(conn, ": ready\n\n")
        hold(conn, :get, owner)
    end
  end

  def call(%{method: "DELETE"} = conn, %{owner: owner, hold_delete: true}),
    do: hold(conn, :delete, owner)

  def call(%{method: "DELETE"} = conn, %{owner: owner}) do
    send(owner, :session_http_delete)
    send_resp(conn, 204, "")
  end

  defp respond(conn, %{"method" => "initialize", "id" => id}, fixture) do
    if take_fail_initialize(fixture) do
      send(fixture.owner, {:session_http_init_failed, id})
      send_resp(conn, 500, "boom")
    else
      conn =
        if Map.get(fixture, :session, true) do
          session = next_session_id(fixture)
          unexpire(fixture, session)
          send(fixture.owner, {:session_http_session, session})
          put_resp_header(conn, "mcp-session-id", session)
        else
          conn
        end

      json(conn, id, %{
        "protocolVersion" => "2025-11-25",
        "capabilities" => %{"tools" => %{}},
        "serverInfo" => %{"name" => "Session fixture", "version" => "1"}
      })
    end
  end

  defp respond(conn, %{"method" => "notifications/initialized"}, %{owner: owner}) do
    send(owner, :session_http_initialized)
    send_resp(conn, 202, "")
  end

  defp respond(
         conn,
         %{"method" => "tools/call", "params" => %{"name" => "expire_once"}},
         %{owner: owner} = fixture
       ) do
    session_id = session_header(conn)
    mark_expired(fixture, session_id)
    send(owner, :observed_expired_call)
    send(owner, {:session_http_post, "expire_once", session_id})

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(
      404,
      JSON.encode!(%{
        jsonrpc: "2.0",
        id: nil,
        error: %{code: -32_600, message: "Session not found"}
      })
    )
  end

  defp respond(
         conn,
         %{"method" => "tools/list", "params" => %{"cursor" => "expire_once"}},
         %{owner: owner} = fixture
       ) do
    session_id = session_header(conn)
    mark_expired(fixture, session_id)
    send(owner, :observed_expired_list)
    send(owner, {:session_http_post, "tools/list", session_id})

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(
      404,
      JSON.encode!(%{
        jsonrpc: "2.0",
        id: nil,
        error: %{code: -32_600, message: "Session not found"}
      })
    )
  end

  defp respond(conn, %{"method" => "tools/list", "id" => id}, fixture) do
    session_id = session_header(conn)

    if expired?(fixture, session_id) do
      send(fixture.owner, {:session_http_post_stale, "tools/list", session_id})

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(
        404,
        JSON.encode!(%{
          jsonrpc: "2.0",
          id: nil,
          error: %{code: -32_600, message: "Session not found"}
        })
      )
    else
      send(fixture.owner, {:session_http_post, "tools/list", session_id})

      json(conn, id, %{
        "tools" => [%{"name" => "echo", "inputSchema" => %{"type" => "object"}}]
      })
    end
  end

  defp respond(
         conn,
         %{"method" => "tools/call", "params" => %{"name" => "echo"}, "id" => id},
         fixture
       ) do
    session_id = session_header(conn)

    if expired?(fixture, session_id) do
      send(fixture.owner, {:session_http_post_stale, "echo", session_id})

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(
        404,
        JSON.encode!(%{
          jsonrpc: "2.0",
          id: nil,
          error: %{code: -32_600, message: "Session not found"}
        })
      )
    else
      send(fixture.owner, {:session_http_post, "echo", session_id})
      json(conn, id, %{"content" => [%{"type" => "text", "text" => session_id}]})
    end
  end

  defp respond(conn, %{"method" => "tools/call", "id" => id}, %{owner: owner}) do
    send(owner, {:held_tool_request, session_header(conn), id})
    hold(conn, :post, owner)
  end

  defp respond(conn, %{"method" => "notifications/cancelled", "params" => params}, fixture) do
    authorized? =
      Enum.all?(Map.get(fixture, :expected_cancel_headers, []), fn {name, value} ->
        get_req_header(conn, name) == [value]
      end)

    send(
      fixture.owner,
      {:cancelled_tool_request, session_header(conn), params["requestId"], authorized?}
    )

    send_resp(conn, 202, "")
  end

  defp respond(conn, %{"method" => "notifications/" <> _}, %{owner: owner}) do
    send(owner, :session_http_notification)
    send_resp(conn, 202, "")
  end

  defp respond(conn, _request, _fixture) do
    send_resp(conn, 202, "")
  end

  defp json(conn, id, result) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(200, JSON.encode!(%{"jsonrpc" => "2.0", "id" => id, "result" => result}))
  end

  defp hold(%{adapter: {Bandit.Adapter, %{transport: %{socket: socket}}}}, method, owner) do
    send(owner, {:session_http_held, method, self()})
    result = ThousandIsland.Socket.recv(socket, 0, 10_000)
    send(owner, {:session_http_closed, method, result})
    exit(:normal)
  end

  defp session_header(conn) do
    case get_req_header(conn, "mcp-session-id") do
      [session | _] when is_binary(session) -> session
      _ -> ""
    end
  end

  defp expiry_table(%{expiry_table: table}) when is_reference(table) or is_atom(table) do
    if table_valid?(table), do: table, else: nil
  end

  defp expiry_table(_fixture), do: nil

  defp table_valid?(table) do
    :ets.info(table) != :undefined
  rescue
    _ -> false
  catch
    _, _ -> false
  end

  defp expired?(_fixture, ""), do: false

  defp expired?(fixture, session_id) when is_binary(session_id) do
    case expiry_table(fixture) do
      nil -> false
      table -> :ets.member(table, {:expired, session_id})
    end
  end

  defp mark_expired(_fixture, ""), do: :ok

  defp mark_expired(fixture, session_id) when is_binary(session_id) do
    case expiry_table(fixture) do
      nil -> :ok
      table -> :ets.insert(table, {{:expired, session_id}, true})
    end

    :ok
  end

  defp unexpire(_fixture, ""), do: :ok

  defp unexpire(fixture, session_id) when is_binary(session_id) do
    case expiry_table(fixture) do
      nil -> :ok
      table -> :ets.delete(table, {:expired, session_id})
    end

    :ok
  end

  defp take_fail_initialize(fixture) do
    case expiry_table(fixture) do
      nil ->
        false

      table ->
        init_count =
          case :ets.lookup(table, :init_count) do
            [{:init_count, c}] -> c
            _ -> 0
          end

        :ets.insert(table, {:init_count, init_count + 1})

        cond do
          fail_counter?(table, :fail_initializes) -> true
          init_count >= 1 and fail_counter?(table, :fail_reconnect_initializes) -> true
          true -> false
        end
    end
  end

  defp fail_counter?(table, key) do
    case :ets.lookup(table, key) do
      [{^key, n}] when is_integer(n) and n > 0 ->
        :ets.insert(table, {key, n - 1})
        true

      _ ->
        false
    end
  end

  defp take_fail_get(fixture) do
    case expiry_table(fixture) do
      nil ->
        false

      table ->
        case :ets.lookup(table, :fail_gets) do
          [{:fail_gets, n}] when is_integer(n) and n > 0 ->
            :ets.insert(table, {:fail_gets, n - 1})
            true

          _ ->
            false
        end
    end
  end

  defp next_session_id(%{reuse_session_id: true} = fixture) do
    case expiry_table(fixture) do
      nil ->
        "owned-session-#{System.unique_integer([:positive])}"

      table ->
        case :ets.lookup(table, :reuse_id) do
          [{:reuse_id, session}] when is_binary(session) ->
            session

          _ ->
            session = "owned-session-#{System.unique_integer([:positive])}"
            :ets.insert(table, {:reuse_id, session})
            session
        end
    end
  end

  defp next_session_id(%{reuse_session_id: session}) when is_binary(session) do
    session
  end

  defp next_session_id(_fixture) do
    "owned-session-#{System.unique_integer([:positive])}"
  end
end
