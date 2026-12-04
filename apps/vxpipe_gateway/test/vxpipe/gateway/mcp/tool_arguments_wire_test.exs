defmodule Vxpipe.Gateway.MCP.ToolArgumentsWireTest do
  use ExUnit.Case, async: true

  import Plug.Conn
  import Plug.Test

  alias Vxpipe.Calls.Tenant
  alias Vxpipe.Gateway.Test.MCPOAuth
  alias Vxpipe.Gateway.MCP.{Admission, Endpoint}

  @key "AAAAAAAAAAAAAAAA"
  @version "2025-11-25"

  setup do
    actor = MCPOAuth.actor(@key)
    admission = start_supervised!({Admission, name: nil})
    store = start_supervised!({Vxpipe.Gateway.MCP.SessionStore, name: nil})

    options = [
      enabled: true,
      issuer: "https://localhost",
      resource: "https://localhost/mcp",
      allowed_hosts: ["localhost"],
      admission: admission,
      session_store: store,
      authentication: {__MODULE__, actor},
      call_options: [admin_repository: {__MODULE__, self()}]
    ]

    %{options: options}
  end

  test "page_size 1.0 is rejected before dispatch", %{options: options} do
    session = initialize(options)

    response = invoke(options, session, 2, "list_tenants", %{"page_size" => 1.0})

    assert response.status == 400
    assert %{"error" => %{"code" => -32602}} = JSON.decode!(response.resp_body)
    refute_received {:search, _, _, _}
  end

  def authenticate(actor, _secret), do: {:ok, actor}

  def search_tenants(owner, scope, _query, limit, offset) do
    send(owner, {:search, scope, limit, offset})
    {:ok, {[tenant()], 1}}
  end

  def tenant_candidates(_owner, _scope, _limit), do: {:ok, {[tenant()]}}

  defp tenant, do: %Tenant{key: @key, name: "Fixture", inserted_at: ~U[2026-10-15 00:00:00Z]}

  defp initialize(options) do
    response =
      request(options, nil, "initialize", 1, %{
        "protocolVersion" => @version,
        "capabilities" => %{},
        "clientInfo" => %{"name" => "fixture", "version" => "1"}
      })

    assert response.status == 200
    [session] = get_resp_header(response, "mcp-session-id")
    Vxpipe.Gateway.Test.MCPSession.close_on_exit(response)
    session
  end

  defp invoke(options, session, id, name, arguments),
    do: request(options, session, "tools/call", id, %{"name" => name, "arguments" => arguments})

  defp request(options, session, method, id, params) do
    body = %{jsonrpc: "2.0", id: id, method: method, params: params}

    conn =
      conn(:post, "https://localhost/mcp", JSON.encode!(body))
      |> put_req_header("authorization", "Bearer synthetic")
      |> put_req_header("content-type", "application/json")
      |> put_req_header("mcp-protocol-version", @version)

    conn = if session, do: put_req_header(conn, "mcp-session-id", session), else: conn
    Endpoint.call(conn, Endpoint.init(options))
  end
end
