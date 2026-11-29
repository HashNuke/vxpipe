defmodule Vxpipe.Providers.AssemblyAI.Connection do
  @moduledoc false
  alias Vxpipe.Providers.APIKeyCredential

  def new(protocol, options) do
    with true <- Keyword.keyword?(options),
         true <- length(options) == length(Enum.uniq_by(options, &elem(&1, 0))),
         {key, public} <- Keyword.pop(options, :api_key),
         :ok <- APIKeyCredential.validate("api_key", %{"api_key" => key}),
         {:ok, settings} <- protocol.public_options(public) do
      {:ok, struct!(protocol, Map.put(settings, :api_key, key))}
    else
      _ -> {:error, :invalid_configuration}
    end
  end

  def websocket(endpoint, query, key) do
    %{url: endpoint <> "?" <> URI.encode_query(query), headers: [{"authorization", key}]}
  end
end
