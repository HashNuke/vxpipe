defmodule Vxpipe.Providers.Sarvam do
  @moduledoc "Sarvam API subscription credentials."
  @behaviour Vxpipe.Providers

  @impl true
  def id, do: "sarvam"

  @impl true
  def capabilities do
    %{
      credential: Vxpipe.Providers.APIKeyCredential,
      credential_validation: Vxpipe.Providers.Sarvam.CredentialValidation
    }
  end
end
