defmodule Vxpipe.Console.PlatformMCPConsoleTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Console.{MCPOAuthReturnLocation, RoutePermission}

  test "platform return locations stay inside platform services" do
    assert {:ok, "/platform/services"} = MCPOAuthReturnLocation.validate(:platform, nil)

    assert {:ok, "/platform/services/ai"} =
             MCPOAuthReturnLocation.validate(:platform, "/platform/services/ai")

    assert MCPOAuthReturnLocation.connected(:platform, nil) ==
             "/platform/services?mcp=connected"

    assert MCPOAuthReturnLocation.failed(:platform, nil, :oauth_consent_denied) ==
             "/platform/services?mcp=denied"
  end

  test "platform return locations reject tenant paths and open redirects" do
    for path <- [
          "/t/AAAAAAAAAAAAAAAA/services",
          "https://other.test",
          "/platform/services/../account",
          "/platform/services/search/extra"
        ] do
      assert {:error, :invalid_oauth_return_location} =
               MCPOAuthReturnLocation.validate(:platform, path)
    end
  end

  test "platform custom MCP routes require installation permissions" do
    assert RoutePermission.for_request("POST", ["api", "platform", "mcp-discovery"]) ==
             {:installation, "platform_services.write"}

    assert RoutePermission.for_request("GET", ["api", "platform", "mcp-connections"]) ==
             {:installation, "platform_services.read"}

    assert RoutePermission.for_request("POST", ["api", "platform", "mcp-connections"]) ==
             {:installation, "platform_services.write"}

    assert RoutePermission.for_request("POST", [
             "api",
             "platform",
             "mcp-connections",
             "connection-id",
             "reconnect"
           ]) == {:installation, "platform_services.write"}

    assert RoutePermission.for_request("POST", ["api", "platform", "mcp-oauth"]) ==
             {:installation, "platform_services.write"}
  end
end
