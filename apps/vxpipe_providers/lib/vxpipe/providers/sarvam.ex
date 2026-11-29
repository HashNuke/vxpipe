defmodule Vxpipe.Providers.Sarvam do
  @moduledoc "Sarvam speech recognition and synthesis."
  @behaviour Vxpipe.Providers

  @impl true
  def id, do: "sarvam"

  @impl true
  def capabilities do
    %{
      credential: Vxpipe.Providers.APIKeyCredential,
      credential_validation: Vxpipe.Providers.Sarvam.CredentialValidation,
      stt: Vxpipe.Providers.Sarvam.STTSession,
      tts: Vxpipe.Providers.Sarvam.TTSSession
    }
  end
end
