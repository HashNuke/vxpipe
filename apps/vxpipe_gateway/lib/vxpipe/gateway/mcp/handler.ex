defmodule Vxpipe.Gateway.MCP.Handler do
  @moduledoc "MCP House catalog backed by the authorized Vxpipe operations."

  use McpHouse.Server,
    name: "vxpipe",
    version: to_string(Application.spec(:vxpipe_gateway, :vsn)),
    protocol_versions: ["2025-11-25", "2025-06-18", "2025-03-26"],
    tool_visible?: &__MODULE__.visible?/2

  alias Vxpipe.Gateway.MCP.Tools

  @impl McpHouse.Server
  def tools(options) do
    timeout = Keyword.fetch!(options, :handler_timeout)
    create_timeout = Keyword.fetch!(options, :call_creation_timeout)

    Enum.map(Tools.definitions(), fn operation ->
      tool(operation.name,
        description: operation.description,
        annotations: operation.annotations,
        input_schema: operation.inputSchema |> JSON.encode!() |> JSON.decode!(),
        handler_timeout: if(operation.name == "create_call", do: create_timeout, else: timeout),
        handler: &__MODULE__.invoke/2
      )
    end)
  end

  @doc false
  def visible?(name, conn), do: Enum.any?(Tools.list(conn.assigns.mcp_actor), &(&1.name == name))

  @doc false
  def invoke(_wire_arguments, conn) do
    %{mcp_actor: actor, mcp_tool: {name, arguments}, mcp_call_options: options} = conn.assigns

    case Tools.call(actor, name, arguments, options) do
      {:ok, value} -> {:ok, value}
      {:error, reason} -> {:error, %{error: Tools.error(name, reason)}}
    end
  end
end
