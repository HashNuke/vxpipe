defmodule Vxpipe.Gateway.MCP.FlowToolsSequenceTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Calls.{Administration, TestMemoryRepository}
  alias Vxpipe.Gateway.MCP.{Admission, Endpoint}
  alias Vxpipe.Gateway.Test.MCPOAuth
  import Plug.Conn
  import Plug.Test

  @version "2025-11-25"

  setup do
    repository = start_supervised!(TestMemoryRepository)

    calls_options = [
      credential_repository: {TestMemoryRepository, repository},
      flow_repository: {TestMemoryRepository, repository},
      admin_repository: {__MODULE__, self()},
      provider_credential_repository: {__MODULE__, self()},
      mcp_connection_repository: {__MODULE__, self()},
      registries: %{host_tools: %{}}
    ]

    {:ok, tenant, _} = Administration.bootstrap_tenant("MCP sequence", [:admin], calls_options)
    actor = MCPOAuth.actor(tenant.key, :flows)
    admission = start_supervised!({Admission, name: nil})

    endpoint = [
      enabled: true,
      issuer: "https://localhost",
      resource: "https://localhost/mcp",
      allowed_hosts: ["localhost"],
      admission: admission,
      authentication: {__MODULE__, actor},
      call_options: calls_options
    ]

    %{endpoint: endpoint, tenant: tenant, calls_options: calls_options}
  end

  test "update with a fresh base appends, stale base conflicts without silent retry", ctx do
    session = initialize(ctx.endpoint)

    created =
      invoke(ctx.endpoint, session, 2, "create_flow", %{
        tenant_key: ctx.tenant.key,
        flow_definition: source()
      })
      |> result()

    assert created["isError"] == false
    id = created["structuredContent"]["flow_id"]

    numbered =
      source()
      |> Map.put("participant_key_sequence", 1)
      |> put_in(["participants", "p1"], %{
        "type" => "agent",
        "prompt" => String.duplicate("Help. ", 20)
      })

    updated =
      invoke(ctx.endpoint, session, 3, "update_flow", %{
        tenant_key: ctx.tenant.key,
        flow_id: id,
        flow_definition: numbered,
        base_revision: 1
      })
      |> result()

    assert updated["isError"] == false
    assert updated["structuredContent"]["revision"] == 2

    stale =
      invoke(ctx.endpoint, session, 4, "update_flow", %{
        tenant_key: ctx.tenant.key,
        flow_id: id,
        flow_definition:
          Map.put(numbered, "participant_key_sequence", 2)
          |> put_in(["participants", "p2"], %{
            "type" => "agent",
            "prompt" => String.duplicate("Help. ", 20)
          }),
        base_revision: 1
      })
      |> result()

    assert stale["isError"] == true

    assert stale["structuredContent"]["error"]["code"] == "revision_conflict"

    # No silent retry: latest is still revision 2.
    assert {:ok, %{latest_revision: 2}} =
             Vxpipe.Calls.fetch_operator_flow(
               MCPOAuth.actor(ctx.tenant.key, :flows),
               ctx.tenant.key,
               id,
               ctx.calls_options
             )
  end

  def authenticate(actor, _secret), do: {:ok, actor}
  def list(_owner, _tenant), do: {:ok, []}

  defp source do
    %{
      "schema_version" => "20261128.01",
      "defaults" => %{
        "model_type" => "llm",
        "capabilities" => %{
          "speech_to_text" => %{"provider" => "morse", "model" => "morse"},
          "model_inference" => %{"provider" => "fixture", "model" => "test"},
          "text_to_speech" => %{"provider" => "morse", "model" => "morse"}
        }
      },
      "incoming_call" => %{"caller" => "caller", "handled_by" => "assistant"},
      "participants" => %{
        "caller" => %{
          "type" => "human",
          "connection" => %{"service" => "web", "mode" => "receive", "admission" => "start_call"}
        },
        "assistant" => %{"type" => "agent", "prompt" => String.duplicate("Help. ", 20)}
      }
    }
  end

  defp result(response), do: JSON.decode!(response.resp_body)["result"]

  defp initialize(endpoint) do
    response =
      request(endpoint, nil, 1, "initialize", %{
        protocolVersion: @version,
        capabilities: %{},
        clientInfo: %{name: "fixture", version: "1"}
      })

    assert response.status == 200
    [session] = get_resp_header(response, "mcp-session-id")
    Vxpipe.Gateway.Test.MCPSession.close_on_exit(response)
    session
  end

  defp invoke(endpoint, session, id, name, arguments),
    do: request(endpoint, session, id, "tools/call", %{name: name, arguments: arguments})

  defp request(endpoint, session, id, method, params) do
    conn =
      conn(
        :post,
        "https://localhost/mcp",
        JSON.encode!(%{jsonrpc: "2.0", id: id, method: method, params: params})
      )
      |> put_req_header("authorization", "Bearer synthetic")
      |> put_req_header("content-type", "application/json")
      |> put_req_header("mcp-protocol-version", @version)

    conn = if session, do: put_req_header(conn, "mcp-session-id", session), else: conn
    Endpoint.call(conn, Endpoint.init(endpoint))
  end
end
