defmodule Vxpipe.MCP.WireBudgetFixture do
  @moduledoc false
  # Controlled local listener for credential wire-budget QA. Records request
  # headers privately to the test owner without logging secret values.
  @behaviour Plug

  import Plug.Conn

  def child_spec(options) do
    Supervisor.child_spec(
      {Bandit, plug: {__MODULE__, options}, ip: {127, 0, 0, 1}, port: 0, startup_log: false},
      id: {__MODULE__, make_ref()}
    )
  end

  def endpoint(server) do
    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    "http://127.0.0.1:#{port}/mcp"
  end

  def init(options), do: options

  def call(%{method: "POST"} = conn, options) do
    {:ok, body, conn} = read_body(conn)
    request = JSON.decode!(body)
    method = Map.get(request, "method")
    send(Keyword.fetch!(options, :owner), {:wire_budget_http, method, conn.req_headers})
    respond(conn, request, options)
  end

  def call(%{method: "GET"} = conn, options) do
    send(Keyword.fetch!(options, :owner), {:wire_budget_http, "GET", conn.req_headers})

    conn
    |> put_resp_content_type("text/event-stream")
    |> send_chunked(200)
    |> hold_stream(options)
  end

  def call(%{method: "DELETE"} = conn, options) do
    send(Keyword.fetch!(options, :owner), {:wire_budget_http, "DELETE", conn.req_headers})
    send_resp(conn, 204, "")
  end

  def call(conn, options) do
    send(Keyword.fetch!(options, :owner), {:wire_budget_unexpected, conn.method})
    send_resp(conn, 405, "")
  end

  defp respond(conn, %{"method" => "initialize", "id" => id}, _options) do
    conn = put_resp_header(conn, "mcp-session-id", "wire-budget-session")

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(
      200,
      JSON.encode!(%{
        "jsonrpc" => "2.0",
        "id" => id,
        "result" => %{
          "protocolVersion" => "2025-11-25",
          "capabilities" => %{"tools" => %{}},
          "serverInfo" => %{"name" => "Wire budget", "version" => "1"}
        }
      })
    )
  end

  defp respond(conn, %{"method" => "notifications/initialized"}, _options),
    do: send_resp(conn, 202, "")

  defp respond(conn, %{"method" => "tools/list", "id" => id}, _options) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(
      200,
      JSON.encode!(%{"jsonrpc" => "2.0", "id" => id, "result" => %{"tools" => []}})
    )
  end

  defp respond(conn, %{"method" => "tools/call", "id" => id}, _options) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(
      200,
      JSON.encode!(%{
        "jsonrpc" => "2.0",
        "id" => id,
        "result" => %{"content" => [%{"type" => "text", "text" => "ok"}]}
      })
    )
  end

  defp respond(conn, _request, _options), do: send_resp(conn, 202, "")

  defp hold_stream(conn, _options) do
    receive do
      :close_wire_budget_stream -> conn
    after
      5_000 -> conn
    end
  end
end
