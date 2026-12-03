defmodule Vxpipe.Gateway.MCP.ToolArgumentsTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Gateway.MCP.ToolArguments

  @paging %{
    type: "object",
    additionalProperties: false,
    properties: %{
      page: %{type: "integer", minimum: 1, maximum: 50, default: 1},
      page_size: %{type: "integer", minimum: 1, maximum: 50, default: 25}
    }
  }

  @with_required %{
    type: "object",
    additionalProperties: false,
    properties: %{
      tenant_key: %{type: "string", pattern: "^[A-Za-z0-9_-]{16}$"}
    },
    required: ["tenant_key"]
  }

  test "rejects float 1.0 for integer schema" do
    assert {:error, :invalid_tool_arguments} =
             ToolArguments.validate(%{"page_size" => 1.0}, @paging)
  end

  test "accepts atom keys and returns string keys with defaults" do
    assert {:ok, validated} = ToolArguments.validate(%{page_size: 1}, @paging)
    assert validated == %{"page" => 1, "page_size" => 1}
  end

  test "accepts atom keys for required fields" do
    assert {:ok, validated} =
             ToolArguments.validate(%{tenant_key: "AAAAAAAAAAAAAAAA"}, @with_required)

    assert validated == %{"tenant_key" => "AAAAAAAAAAAAAAAA"}
  end
end
