defmodule Vxpipe.Console.PlatformCustomMCPInheritanceTest do
  use Vxpipe.Console.Test.OutboundMCPOAuthCase, async: false

  alias Vxpipe.Calls.{Administration, MCPTransportCredentials, SavedMCPCatalog}
  alias Vxpipe.Console.Endpoint

  @tag mode: "cimd"
  test "platform consent supplies tenant tools until a tenant connects its own account", data do
    OutboundMCPOAuthServer.configure(data.peer, %{issuer_response: false, expires_in: 60})
    {:ok, other, _} = Administration.bootstrap_tenant("Other consumer", [:admin], data.options)

    handoff =
      platform_request(data, :post, "/mcp-oauth", %{
        "endpoint" => OutboundMCPOAuthServer.resource(),
        "revision" => "draft",
        "auth_method" => "cimd",
        "return_to" => "/platform/services"
      })
      |> json_response(201)

    response = callback(data, authorize(data, handoff))
    assert response.status == 303

    assert ["/platform/services?mcp=connected" <> _] =
             Plug.Conn.get_resp_header(response, "location")

    platform = handoff["connection_id"]
    assert {:ok, [^platform]} = SavedMCPCatalog.names(data.tenant, data.options)
    assert {:ok, [^platform]} = SavedMCPCatalog.names(other.key, data.options)

    OutboundMCPOAuthServer.configure(data.peer, %{expires_in: 3600})

    protocol =
      Keyword.put(
        data.protocol,
        :renewal_runner,
        Keyword.fetch!(data.protocol, :preflight_runner)
      )

    options =
      Keyword.put(data.options, :mcp_oauth_refresh, {Vxpipe.Calls.MCPOAuthProtocol, protocol})

    minted_before = Agent.get(data.peer, & &1.sequence)

    assert {:ok, %{token: platform_token}} =
             MCPTransportCredentials.resolve(options, data.tenant, platform, 1)

    assert {:ok, %{token: ^platform_token}} =
             MCPTransportCredentials.resolve(options, other.key, platform, 1)

    assert Agent.get(data.peer, & &1.sequence) == minted_before + 1

    local = start(data)
    assert_connected(data, authorize(data, local))
    override = local["connection_id"]
    assert override != platform
    assert {:ok, [^override]} = SavedMCPCatalog.names(data.tenant, data.options)
    assert {:error, _} = MCPTransportCredentials.resolve(options, data.tenant, platform, 1)

    assert {:ok, %{token: ^platform_token}} =
             MCPTransportCredentials.resolve(options, other.key, platform, 1)

    assert {:error, _} = MCPTransportCredentials.resolve(options, other.key, override, 1)

    assert request(data, :delete, "/mcp-connections/#{platform}", %{"generation" => 1}).status in [
             403,
             404
           ]

    assert request(data, :delete, "/mcp-connections/#{override}", %{"generation" => 1}).status ==
             200

    assert {:ok, [^platform]} = SavedMCPCatalog.names(data.tenant, data.options)

    assert {:ok, %{token: ^platform_token}} =
             MCPTransportCredentials.resolve(options, data.tenant, platform, 1)

    assert platform_request(data, :delete, "/mcp-connections/#{platform}", %{"generation" => 1}).status ==
             200

    assert {:error, _} = MCPTransportCredentials.resolve(options, other.key, platform, 1)
    assert {:ok, []} = SavedMCPCatalog.names(data.tenant, data.options)
  end

  defp platform_request(data, method, suffix, input) do
    conn = data.page |> recycle() |> Plug.Conn.put_req_header("x-csrf-token", data.csrf)
    conn = %{conn | private: Map.delete(conn.private, :plug_skip_csrf_protection)}
    dispatch(conn, Endpoint, method, "https://localhost/api/platform" <> suffix, input)
  end
end
