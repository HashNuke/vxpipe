defmodule Vxpipe.Providers.Soniox do
  @moduledoc "Soniox project connections and regional service endpoints."
  @behaviour Vxpipe.Providers

  @regions %{
    "us" => "soniox.com",
    "eu" => "eu.soniox.com",
    "jp" => "jp.soniox.com",
    "in" => "in.soniox.com"
  }

  @impl true
  def id, do: "soniox"

  @impl true
  def capabilities do
    %{
      stt: __MODULE__.STTSession,
      tts: __MODULE__.TTSSession,
      credential: __MODULE__.Credential,
      credential_validation: __MODULE__.CredentialValidation
    }
  end

  def endpoints(region) do
    case Map.fetch(@regions, region) do
      {:ok, domain} ->
        {:ok,
         %{
           rest: "https://api." <> domain,
           stt: "wss://stt-rt." <> domain <> "/transcribe-websocket",
           tts: "wss://tts-rt." <> domain <> "/tts-websocket"
         }}

      :error ->
        {:error, :invalid_provider_auth}
    end
  end
end
