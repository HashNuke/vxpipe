defmodule Vxpipe.Providers.AssemblyAI.Connection do
  @moduledoc false
  alias Vxpipe.Providers.{APIKeyCredential, AssemblyAI}

  def new(protocol, kind, options) do
    with true <- Keyword.keyword?(options),
         true <- length(options) == length(Enum.uniq_by(options, &elem(&1, 0))),
         {key, options} <- Keyword.pop(options, :api_key),
         {region, public} <- Keyword.pop(options, :region, AssemblyAI.default_region()),
         :ok <- APIKeyCredential.validate("api_key", %{"api_key" => key}),
         {:ok, endpoints} <- AssemblyAI.endpoints(region),
         {:ok, settings} <- protocol.public_options(public) do
      {:ok,
       struct!(
         protocol,
         Map.merge(settings, %{api_key: key, endpoint: Map.fetch!(endpoints, kind)})
       )}
    else
      _ -> {:error, :invalid_configuration}
    end
  end

  def websocket(endpoint, query, key) do
    %{url: endpoint <> "?" <> URI.encode_query(query), headers: [{"authorization", key}]}
  end
end
