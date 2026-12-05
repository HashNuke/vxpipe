defmodule Vxpipe.Console.MCPOwnerParams do
  @moduledoc "Binds saved MCP operations to the owner selected by the router."
  @behaviour Plug

  @impl true
  def init(options), do: options

  @impl true
  def call(%{assigns: %{mcp_owner: :platform}} = conn, _options) do
    %{conn | params: Map.put(conn.params, "tenant_key", :platform)}
  end

  def call(%{path_params: %{"tenant_key" => key}} = conn, _options) do
    %{conn | params: Map.put(conn.params, "tenant_key", key)}
  end
end
