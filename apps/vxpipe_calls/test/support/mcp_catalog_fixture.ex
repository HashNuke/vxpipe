defmodule Vxpipe.Calls.Test.MCPCatalogFixture do
  def list(result, _tenant), do: result

  def list_effective(result, tenant) when is_binary(tenant), do: list(result, tenant)
end
