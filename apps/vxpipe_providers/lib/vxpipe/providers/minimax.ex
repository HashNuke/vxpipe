defmodule Vxpipe.Providers.MiniMax do
  @moduledoc "MiniMax international speech synthesis."
  @behaviour Vxpipe.Providers

  @impl true
  def id, do: "minimax"

  @impl true
  def capabilities do
    %{
      credential: Vxpipe.Providers.APIKeyCredential,
      credential_validation: Vxpipe.Providers.MiniMax.CredentialValidation,
      tts: Vxpipe.Providers.MiniMax.TTSSession
    }
  end
end
