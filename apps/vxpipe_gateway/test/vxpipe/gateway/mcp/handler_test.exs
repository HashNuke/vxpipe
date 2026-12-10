defmodule Vxpipe.Gateway.MCP.HandlerTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Gateway.MCP.{Handler, Tools}

  test "the module catalog exposes each operation's wire schema, annotations and deadline" do
    tools = Handler.tools(handler_timeout: 150, call_creation_timeout: 800)
    assert Enum.map(tools, & &1.name) == Enum.map(Tools.definitions(), & &1.name)

    for {tool, operation} <- Enum.zip(tools, Tools.definitions()) do
      assert tool.input_schema == operation.inputSchema |> JSON.encode!() |> JSON.decode!()
      assert tool.annotations == operation.annotations
      assert tool.description == operation.description
      assert tool.handler_timeout == if(tool.name == "create_call", do: 800, else: 150)
    end
  end
end
