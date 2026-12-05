defmodule Vxpipe.Calls.MCPTransportCredentialsTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Calls.ResolvedMCPConnection
  alias Vxpipe.Calls.Test.MCPRuntimeFixture
  @now ~U[2026-11-06 12:00:00Z]

  setup do
    saved = %ResolvedMCPConnection{
      connection: %{
        id: "connection",
        tenant_key: "tenant",
        generation: 2,
        auth_method: "oauth",
        status: "connected",
        endpoint: "https://mcp.example.test/mcp"
      },
      secrets: %{
        "access_token" => "old",
        "refresh_token" => "private-refresh",
        "expires_at" => "2026-11-06T12:05:01Z"
      }
    }

    agent = start_supervised!({Agent, fn -> saved end})
    port = {MCPRuntimeFixture, {self(), agent}}

    %{
      agent: agent,
      options: [
        mcp_connection_repository: port,
        mcp_oauth_grant_repository: port,
        mcp_oauth_refresh: port,
        now: fn -> @now end
      ]
    }
  end

  test "session ownership reaches both renewal admission and token exchange", data do
    Agent.update(data.agent, fn saved ->
      %{saved | secrets: Map.put(saved.secrets, "expires_at", DateTime.to_iso8601(@now))}
    end)

    session = self()

    assert {:ok, %{token: "new"}} =
             Vxpipe.Calls.MCPTransportCredentials.resolve(
               data.options,
               "tenant",
               "connection",
               2,
               session
             )

    assert_receive {:renewal_owner, ^session}
    assert_receive {:exchange_owner, ^session}
  end

  test "transport projection exposes only a current token or static method", data do
    assert {:ok, %{auth_method: "oauth", token: "old"}} =
             Vxpipe.Calls.MCPTransportCredentials.resolve(data.options, "tenant", "connection", 2)

    Agent.update(data.agent, fn saved ->
      %{
        saved
        | connection: %{saved.connection | auth_method: "bearer"},
          secrets: %{"token" => "static-private"}
      }
    end)

    assert {:ok, %{auth_method: "bearer", headers: [{"authorization", "Bearer static-private"}]}} =
             Vxpipe.Calls.MCPTransportCredentials.resolve(data.options, "tenant", "connection", 2)

    assert {:error, :mcp_connection_unavailable} =
             Vxpipe.Calls.MCPTransportCredentials.resolve(data.options, "tenant", "connection", 1)
  end

  test "renewal projects the final persisted token and MCP headers without grant secrets", data do
    Agent.update(data.agent, fn saved ->
      %{
        saved
        | secrets:
            Map.merge(saved.secrets, %{
              "expires_at" => DateTime.to_iso8601(@now),
              "headers" => [%{"name" => "X-Workspace", "value" => "synthetic-workspace"}]
            })
      }
    end)

    assert {:ok, result} =
             Vxpipe.Calls.MCPTransportCredentials.resolve(data.options, "tenant", "connection", 2)

    assert result.headers == [
             {"authorization", "Bearer new"},
             {"x-workspace", "synthetic-workspace"}
           ]

    assert result.endpoint == "https://mcp.example.test/mcp"
    refute :erlang.term_to_binary(result) =~ "private-refresh"
    assert_received :refreshed
  end

  test "cleanup resolves a current grant without renewing a near-expiry token", data do
    Agent.update(data.agent, fn saved ->
      %{saved | secrets: Map.put(saved.secrets, "expires_at", "2026-11-06T12:00:10Z")}
    end)

    assert {:ok, %{auth_method: "oauth", token: "old"} = current} =
             Vxpipe.Calls.MCPTransportCredentials.resolve_cleanup(
               data.options,
               "tenant",
               "connection",
               2
             )

    assert current.headers == [{"authorization", "Bearer old"}]
    refute_received :refreshed
    refute :erlang.term_to_binary(current) =~ "private-refresh"
  end

  test "cleanup rejects expired, claimed, disconnected and replaced grants without renewal",
       data do
    original = Agent.get(data.agent, & &1)

    for saved <- [
          %{
            original
            | secrets: Map.put(original.secrets, "expires_at", DateTime.to_iso8601(@now))
          },
          %{
            original
            | secrets:
                Map.put(original.secrets, "refresh_claim", %{
                  "deadline" => DateTime.to_unix(@now) + 30
                })
          },
          %{original | connection: %{original.connection | status: "disconnected"}},
          %{original | connection: %{original.connection | generation: 3}}
        ] do
      Agent.update(data.agent, fn _ -> saved end)

      assert {:error, _reason} =
               Vxpipe.Calls.MCPTransportCredentials.resolve_cleanup(
                 data.options,
                 "tenant",
                 "connection",
                 2
               )

      refute_received :refreshed
    end
  end

  test "submit-time check authorizes the pinned effective grant without listing", data do
    assert :ok =
             Vxpipe.Calls.MCPTransportCredentials.authorize_submission(
               data.options,
               "tenant",
               "connection",
               2
             )

    assert_received {:mcp_authorize_effective, "tenant", "connection", 2}
    refute_received :resolved

    assert {:error, :session_retired} =
             Vxpipe.Calls.MCPTransportCredentials.authorize_submission(
               data.options,
               "tenant",
               "connection",
               1
             )

    Agent.update(data.agent, fn saved ->
      %{saved | connection: %{saved.connection | status: "disconnected"}}
    end)

    assert {:error, :session_retired} =
             Vxpipe.Calls.MCPTransportCredentials.authorize_submission(
               data.options,
               "tenant",
               "connection",
               2
             )

    assert {:error, :session_retired} =
             Vxpipe.Calls.MCPTransportCredentials.authorize_submission(
               data.options,
               "tenant",
               "missing",
               2
             )

    assert {:error, :session_retired} =
             Vxpipe.Calls.MCPTransportCredentials.authorize_submission(
               [],
               "tenant",
               "connection",
               2
             )
  end
end
