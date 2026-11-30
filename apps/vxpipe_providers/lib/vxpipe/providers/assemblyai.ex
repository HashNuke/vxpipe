defmodule Vxpipe.Providers.AssemblyAI do
  @moduledoc "AssemblyAI service capabilities."
  @behaviour Vxpipe.Providers

  @impl true
  def id, do: "assemblyai"

  @impl true
  def capabilities,
    do: %{
      credential: __MODULE__.Credential,
      stt: Vxpipe.Providers.AssemblyAI.STTSession,
      tts: Vxpipe.Providers.AssemblyAI.TTSSession
    }

  @doc "The region used when a saved credential does not name one."
  def default_region, do: "us"

  def endpoints(region) when region in ["us", "eu"] do
    {:ok,
     %{
       stt: "wss://streaming.#{region}.assemblyai.com/v3/ws",
       tts: "wss://tts.#{region}.assemblyai.com/v1/ws"
     }}
  end

  def endpoints(_region), do: {:error, :invalid_provider_auth}
end
