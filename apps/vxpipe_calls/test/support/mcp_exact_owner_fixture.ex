defmodule Vxpipe.Calls.Test.MCPExactOwnerFixture do
  def get({observer, local, _rows}, tenant, id) do
    send(observer, {:exact_get, tenant, id})

    if local.id == id and local.tenant_key == tenant do
      {:ok, local}
    else
      {:error, :mcp_connection_not_found}
    end
  end

  def list_effective({observer, _local, rows}, tenant) when is_binary(tenant) do
    send(observer, {:effective_list, tenant})
    {:ok, rows}
  end
end
