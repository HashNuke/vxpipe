defmodule Vxpipe.Providers.Soniox.Credential do
  @moduledoc false
  @behaviour Vxpipe.Providers.Credential
  alias Vxpipe.Providers.{APIKeyCredential, Soniox}

  @impl true
  defdelegate auth_kind(), to: APIKeyCredential
  @impl true
  defdelegate preview_fields(), to: APIKeyCredential
  @impl true
  def setting_fields, do: ["region"]

  @impl true
  def validate("api_key", %{"region" => region} = payload) do
    with {:ok, _} <- Soniox.endpoints(region) do
      APIKeyCredential.validate("api_key", Map.delete(payload, "region"))
    end
  end

  def validate(_, _), do: {:error, :invalid_provider_auth}
end
