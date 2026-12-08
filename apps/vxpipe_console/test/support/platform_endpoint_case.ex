defmodule Vxpipe.Console.Test.PlatformEndpointCase do
  use ExUnit.CaseTemplate

  import Phoenix.ConnTest
  import Plug.Conn

  alias Vxpipe.Calls
  alias Vxpipe.Console.Test.MCPOAuth
  alias Vxpipe.Console.Endpoint
  alias Vxpipe.Gateway.HTTP.Mount

  alias Vxpipe.Persistence.{
    AccessKeyStore,
    AdminStore,
    FlowStore,
    CallStore,
    CredentialStore,
    Repo
  }

  @endpoint Endpoint
  @version "2025-11-25"

  using do
    quote do
      import Vxpipe.Console.Test.PlatformEndpointCase
    end
  end

  setup do
    if is_nil(Process.whereis(Repo)), do: start_supervised!(Repo)
    owner = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: true)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(owner) end)
    MCPOAuth.configure()
    original = Application.fetch_env!(:vxpipe_calls, Calls)
    mount = Endpoint.config(:gateway_mount)

    on_exit(fn ->
      Application.put_env(:vxpipe_calls, Calls, original)
      Phoenix.Config.put(Endpoint, :gateway_mount, mount)
    end)

    Application.put_env(
      :vxpipe_calls,
      Calls,
      Keyword.merge(original,
        credential_repository: {CredentialStore, Repo},
        access_key_repository: {AccessKeyStore, Repo},
        admin_repository: {AdminStore, Repo},
        flow_repository: {FlowStore, Repo},
        call_repository: {CallStore, Repo},
        registries: %{host_tools: %{}}
      )
    )

    Phoenix.Config.put(
      Endpoint,
      :gateway_mount,
      Mount.init(
        mcp: [
          enabled: true,
          issuer: "https://localhost",
          resource: MCPOAuth.resource(),
          allowed_hosts: ["localhost"]
        ],
        call_admission: [
          enabled: true,
          browser_auth: {Vxpipe.Console.ProductAPIAuthentication, []}
        ],
        tenant_directory: [enabled: true],
        flow_reads: [enabled: true],
        flow_authoring: [enabled: true]
      )
    )

    {:ok, tenant, key} = Calls.bootstrap_tenant("MCP endpoint fixture", [:calls])
    %{tenant: tenant, key: key, oauth: MCPOAuth.equivalent_to_api_key(key.secret)}
  end

  def session(secret) do
    initialized = request(secret, "initialize", 1, nil, initialize_params())
    [session] = get_resp_header(initialized, "mcp-session-id")

    Vxpipe.Gateway.Test.MCPSession.close_on_exit(initialized)

    session
  end

  def rest(secret, path),
    do:
      build_conn()
      |> put_req_header("authorization", "Bearer " <> secret)
      |> get("https://localhost" <> path)

  def rest_write(secret, method, path, body, headers \\ []) do
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> secret)
      |> put_req_header("content-type", "application/json")

    conn =
      Enum.reduce(headers, conn, fn {key, value}, conn -> put_req_header(conn, key, value) end)

    dispatch(conn, Endpoint, method, "https://localhost" <> path, JSON.encode!(body))
  end

  def tool(secret, session, id, name, arguments) do
    request(secret, "tools/call", id, session, %{name: name, arguments: arguments})
    |> json_response(200)
    |> Map.fetch!("result")
  end

  def request(secret, method, id, session, params \\ %{}) do
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> secret)
      |> put_req_header("content-type", "application/json")
      |> put_req_header("accept", "application/json, text/event-stream")
      |> put_req_header("mcp-protocol-version", @version)

    conn = if session, do: put_req_header(conn, "mcp-session-id", session), else: conn

    post(
      conn,
      "https://localhost/mcp",
      JSON.encode!(%{jsonrpc: "2.0", id: id, method: method, params: params})
    )
  end

  def initialize_params do
    %{
      protocolVersion: @version,
      capabilities: %{},
      clientInfo: %{name: "vxpipe-local-client", version: "1"}
    }
  end
end
