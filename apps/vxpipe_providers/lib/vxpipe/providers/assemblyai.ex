defmodule Vxpipe.Providers.AssemblyAI do
  @moduledoc "AssemblyAI service capabilities."
  @behaviour Vxpipe.Providers

  @impl true
  def id, do: "assemblyai"

  @impl true
  def capabilities,
    do: %{
      credential: Vxpipe.Providers.APIKeyCredential,
      stt: Vxpipe.Providers.AssemblyAI.STTSession,
      tts: Vxpipe.Providers.AssemblyAI.TTSSession
    }
end
