defmodule Vxpipe.MCP.Test.RuntimeAuthFixture do
  def resolve({owner, _result} = context, tenant, id, generation, session) do
    send(owner, {:resolved_owner, session})
    resolve(context, tenant, id, generation)
  end

  def resolve({owner, result}, tenant, id, generation) do
    send(owner, {:resolved, tenant, id, generation})
    result = if is_map(result), do: Map.fetch!(result, :request), else: result
    result(result)
  end

  def authorize_submission({_owner, %{admission: check}}, _tenant, _id, _generation), do: check.()
  def authorize_submission(_context, _tenant, _id, _generation), do: :ok

  def resolve_cleanup({owner, result}, tenant, id, generation) do
    send(owner, {:cleanup_resolved, tenant, id, generation})
    result = if is_map(result), do: Map.fetch!(result, :cleanup), else: result
    result(result)
  end

  defp result(result) do
    result = if is_function(result, 0), do: result.(), else: result

    case result do
      {:ok, data} -> {:ok, Map.put_new(data, :endpoint, "https://mcp.example.test/mcp")}
      error -> error
    end
  end
end
