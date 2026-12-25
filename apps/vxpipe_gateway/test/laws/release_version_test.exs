defmodule Vxpipe.Gateway.ReleaseVersionLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  @moduletag :laws

  # Snapshot the default MCP mount and the built OTP application. The endpoint
  # test covers the actual handshake, including JSON serialization.
  @installed to_string(Application.spec(:vxpipe_gateway, :vsn))
  @advertised Vxpipe.Gateway.MCP.Handler.init(handler_timeout: 150, call_creation_timeout: 800).info.version

  laws "release metadata" do
    law(mcp_reports_installed_version(), expects: @advertised == @installed)
  end
end
