defmodule Vxpipe.Providers.MiniMax.Credential do
  @moduledoc false
  @behaviour Vxpipe.Providers.Credential
  alias Vxpipe.Providers.{APIKeyCredential, MiniMax}

  @impl true
  defdelegate auth_kind(), to: APIKeyCredential

  @impl true
  defdelegate preview_fields(), to: APIKeyCredential

  @impl true
  def setting_fields, do: ["region"]

  @impl true
  def setting_defaults, do: %{"region" => MiniMax.default_region()}

  @impl true
  def validate(kind, %{"region" => region} = payload) do
    with {:ok, _} <- MiniMax.endpoints(region) do
      APIKeyCredential.validate(kind, Map.delete(payload, "region"))
    end
  end

  def validate(kind, payload), do: APIKeyCredential.validate(kind, payload)
end
