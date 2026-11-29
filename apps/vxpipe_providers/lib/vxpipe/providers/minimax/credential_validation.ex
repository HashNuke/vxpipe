defmodule Vxpipe.Providers.MiniMax.CredentialValidation do
  @moduledoc "Read-only international account voice inventory probe."
  @behaviour Vxpipe.Providers.CredentialValidation

  @impl true
  def request("api_key", %{"api_key" => key} = payload) when map_size(payload) == 1 do
    with :ok <- Vxpipe.Providers.APIKeyCredential.validate("api_key", payload) do
      {:ok,
       [
         method: :post,
         url: "https://api.minimax.io/v1/get_voice",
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
