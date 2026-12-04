defmodule Vxpipe.Gateway.Test.MCPSession do
  @moduledoc false

  alias Vxpipe.Gateway.MCP.SessionStore

  def close_on_exit(initialized) do
    [session] = Plug.Conn.get_resp_header(initialized, "mcp-session-id")
    [version] = Plug.Conn.get_resp_header(initialized, "mcp-protocol-version")
    principal = initialized.assigns.mcp_identity

    ExUnit.Callbacks.on_exit(fn ->
      SessionStore.close(SessionStore, session, principal, version)
    end)
  end
end
