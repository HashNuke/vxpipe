defmodule Vxpipe.AgentRuntime.ModelDecodeCache do
  @moduledoc "Keeps one decoded models.dev revision per supported provider on this node."
  use Agent

  def start_link(_opts), do: Agent.start_link(fn -> %{} end, name: __MODULE__)

  def records(key, row, provider) do
    case Agent.get(__MODULE__, &Map.get(&1, key)) do
      {digest, records} when digest == row.digest ->
        records

      _ ->
        records = decode(row.value, provider)

        Agent.update(__MODULE__, &Map.put(&1, key, {row.digest, records}))
        records
    end
  end

  defp decode(value, provider) do
    case Jason.decode(value) do
      {:ok, %{"models" => records}} when is_list(records) ->
        for record <- records,
            {:ok, model} <- [Vxpipe.AgentRuntime.ModelCatalogRecord.model(record, provider)],
            do: Vxpipe.AgentRuntime.ModelOverrides.catalog_execution_hints(model)

      _ ->
        []
    end
  end
end
