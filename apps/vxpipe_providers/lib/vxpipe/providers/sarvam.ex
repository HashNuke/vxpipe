defmodule Vxpipe.Providers.Sarvam do
  @moduledoc "Sarvam speech and chat models."
  @behaviour Vxpipe.Providers

  @impl true
  def id, do: "sarvam"

  @impl true
  def capabilities do
    %{
      credential: Vxpipe.Providers.APIKeyCredential,
      credential_validation: Vxpipe.Providers.Sarvam.CredentialValidation,
      llm: Vxpipe.AgentRuntime.Provider.ReqLLM,
      stt: Vxpipe.Providers.Sarvam.STTSession,
      tts: Vxpipe.Providers.Sarvam.TTSSession
    }
  end
end
