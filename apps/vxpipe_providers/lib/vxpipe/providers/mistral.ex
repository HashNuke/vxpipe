defmodule Vxpipe.Providers.Mistral do
  @moduledoc "Mistral's declared service capabilities. Model inference belongs to ReqLLM."
  @behaviour Vxpipe.Providers

  @impl true
  def id, do: "mistral"

  @impl true
  def capabilities do
    %{
      tts: Vxpipe.Providers.Mistral.TTSSession,
      stt: Vxpipe.Providers.Mistral.STTSession,
      llm: Vxpipe.AgentRuntime.Provider.ReqLLM,
      credential: Vxpipe.Providers.APIKeyCredential,
      credential_validation: Vxpipe.Providers.Mistral.CredentialValidation
    }
  end
end
