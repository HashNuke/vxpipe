defmodule Vxpipe.AgentRuntime.ProviderCatalogRepository do
  @moduledoc "Host-supplied catalog storage. Private reads carry the resolved credential identity."
  @type scope :: :public | {String.t(), String.t(), pos_integer()}
  @callback fetch(term(), String.t(), pos_integer(), scope()) :: {:ok, map()} | :miss
  @callback put(term(), String.t(), pos_integer(), binary(), DateTime.t(), scope()) ::
              :ok | {:error, :invalid_scope}

  def fetch(repository, key, format, scope \\ :public)
  def fetch(nil, _key, _format, _scope), do: :miss
  def fetch({module, context}, key, format, scope), do: module.fetch(context, key, format, scope)
end
