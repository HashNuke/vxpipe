defmodule Vxpipe.CallEngine.Tool.DataRequestTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.Tool.{DataRequest, PlatformCatalog}

  test "the platform exposes one argument-free data request action" do
    assert {:ok, DataRequest} = PlatformCatalog.fetch("data_request")
    assert PlatformCatalog.action?(DataRequest)
    assert [definition] = Enum.filter(PlatformCatalog.definitions(), &(&1.name == "data_request"))
    assert definition == DataRequest.definition()

    assert definition.parameters == %{
             "type" => "object",
             "properties" => %{},
             "additionalProperties" => false
           }
  end
end
