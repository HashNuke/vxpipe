defmodule Vxpipe.MCP.HouseCheckTest do
  use ExUnit.Case, async: false

  alias Vxpipe.MCP.{
    CheckHTTPFixture,
    ConnectionCheck,
    HouseClient,
    HouseRuntime,
    StaticConfiguration
  }

  test "connection check discovers and deletes through House at real boundary" do
    server = start_supervised!({CheckHTTPFixture, owner: self()})
    config = config(CheckHTTPFixture.endpoint(server))

    assert {:ok, %{catalog: []}} =
             ConnectionCheck.run_loopback_test("tenant", config,
               runtime: HouseRuntime,
               protocol: HouseClient
             )

    assert_receive {:check_http, "DELETE", headers}, 500
    assert {"mcp-session-id", "check-fixture-session"} in headers
    refute_received {:check_http_unexpected, _}
  end

  defp config(endpoint) do
    {:ok, config} =
      StaticConfiguration.new(%{
        "endpoint" => "https://example.test/mcp",
        "auth_method" => "none",
        "credentials" => %{}
      })

    %{config | endpoint: endpoint}
  end
end
