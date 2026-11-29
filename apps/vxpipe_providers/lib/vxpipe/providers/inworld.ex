defmodule Vxpipe.Providers.Inworld do
  @moduledoc "Inworld speech recognition and synthesis."
  @behaviour Vxpipe.Providers

  @impl true
  def id, do: "inworld"

  @impl true
  def capabilities do
    %{
      credential: Vxpipe.Providers.APIKeyCredential,
      credential_validation: Vxpipe.Providers.Inworld.CredentialValidation,
      stt: Vxpipe.Providers.Inworld.STTSession,
      tts: Vxpipe.Providers.Inworld.TTSSession
    }
  end
end
