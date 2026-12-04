defmodule Vxpipe.Gateway.MCP.Handler do
  @moduledoc "MCP House catalog backed by the authorized Vxpipe operations."

  alias Vxpipe.Gateway.MCP.Tools

  def init(options) do
    timeout = Keyword.fetch!(options, :handler_timeout)
    create_timeout = Keyword.fetch!(options, :call_creation_timeout)

    tools =
      Enum.map(Tools.definitions(), fn tool ->
        %{
          name: tool.name,
          description: tool.description,
          annotations: tool.annotations,
          input_schema: tool.inputSchema |> JSON.encode!() |> JSON.decode!(),
          handler_timeout: if(tool.name == "create_call", do: create_timeout, else: timeout),
          handler: &__MODULE__.invoke/2
        }
      end)

    McpHouse.Server.init(
      name: "vxpipe",
      version: "0.1.0",
      protocol_versions: ["2025-11-25", "2025-06-18", "2025-03-26"],
      handler_timeout: timeout,
      tools: tools,
      tool_visible?: &__MODULE__.visible?/2
    )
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
