defmodule Vxpipe.Providers.Soniox.CredentialValidation do
  @moduledoc false
  @behaviour Vxpipe.Providers.CredentialValidation
  alias Vxpipe.Providers.Soniox

  @impl true
  def request(kind, payload) do
    with :ok <- Soniox.Credential.validate(kind, payload),
         {:ok, endpoints} <- Soniox.endpoints(payload["region"]) do
      {:ok,
       [
         method: :get,
         url: endpoints.rest <> "/v1/models",
         headers: [{"authorization", "Bearer " <> payload["api_key"]}]
       ]}
    end
  end
end
