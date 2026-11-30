defmodule Vxpipe.Providers.MiniMax.CredentialValidation do
  @moduledoc "Read-only regional account voice inventory probe."
  @behaviour Vxpipe.Providers.CredentialValidation
  alias Vxpipe.Providers.MiniMax
  alias Vxpipe.Providers.MiniMax.Credential

  @impl true
  def request("api_key", %{"api_key" => key} = payload) do
    with :ok <- Credential.validate("api_key", payload),
         {:ok, endpoints} <-
           MiniMax.endpoints(Map.get(payload, "region", MiniMax.default_region())) do
      {:ok,
       [
         method: :post,
         url: endpoints.voices,
         json: %{voice_type: "all"},
         headers: [{"authorization", "Bearer " <> key}]
       ]}
    end
  end

  def request(_, _), do: {:error, :provider_validation_unsupported}

  def classify(200, %{"base_resp" => %{"status_code" => 0}}), do: :ok

  def classify(200, %{"base_resp" => %{"status_code" => code}}) when code in [1004, 2049],
    do: {:error, :provider_credential_rejected}

  def classify(401, _), do: {:error, :provider_credential_rejected}
  def classify(_, _), do: {:error, :provider_validation_unavailable}
end
