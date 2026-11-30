defmodule Vxpipe.Providers.MiniMax do
  @moduledoc "MiniMax speech synthesis and regional endpoints."
  @behaviour Vxpipe.Providers

  @impl true
  def id, do: "minimax"

  @impl true
  def capabilities do
    %{
      credential: __MODULE__.Credential,
      credential_validation: Vxpipe.Providers.MiniMax.CredentialValidation,
      tts: Vxpipe.Providers.MiniMax.TTSSession
    }
  end

  @hosts %{"global" => "api.minimax.io", "cn" => "api.minimax.cn"}

  def default_region, do: "global"

  def endpoints(region) do
    case Map.fetch(@hosts, region) do
      {:ok, host} ->
        {:ok, %{voices: "https://#{host}/v1/get_voice", tts: "wss://#{host}/ws/v1/t2a_v2"}}

      :error ->
        {:error, :invalid_provider_auth}
    end
  end
end
