defmodule Vxpipe.Providers.MorseCodeApi.BaseUrlResolutionTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine.Flow.CapabilitySelection
  alias Vxpipe.CallEngine.PlanStartup.SpeechProviderResolution
  alias Vxpipe.CallEngine.TestTenantCredentialSource
  alias Vxpipe.Providers.MorseCodeApi.{TTSSession, STTSession}

  setup do
    previous = Application.fetch_env(:vxpipe_providers, :morse_code_api)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:vxpipe_providers, :morse_code_api, value)
        :error -> Application.delete_env(:vxpipe_providers, :morse_code_api)
      end
    end)
  end

  test "TTS resolves a tenant base URL with no key" do
    Application.delete_env(:vxpipe_providers, :morse_code_api)

    assert {:ok, selection} =
             CapabilitySelection.new(
               %{provider: "morse_code_api", model: "morse_v1"},
               :text_to_speech,
               []
             )

    options = [
      credential_source:
        {TestTenantCredentialSource,
         {self(),
          %{
            {"tenant", "morse_code_api", "default"} => %{
              "base_url" => "https://morsecode.vxpipe.com"
            }
          }}},
      text_to_speech: [providers: %{TTSSession => []}]
    ]

    assert {:ok, {TTSSession, config}, _settings} =
             SpeechProviderResolution.resolve_provider(
               selection,
               "tenant",
               options,
               :text_to_speech
             )

    assert config.endpoint == "https://morsecode.vxpipe.com"
    assert config.api_key == nil
  end

  test "STT resolves a tenant base URL with no key" do
    Application.delete_env(:vxpipe_providers, :morse_code_api)

    assert {:ok, selection} =
             CapabilitySelection.new(
               %{provider: "morse_code_api", model: "morse_stt_v1"},
               :speech_to_text,
               []
             )

    options = [
      credential_source:
        {TestTenantCredentialSource,
         {self(),
          %{
            {"tenant", "morse_code_api", "default"} => %{
              "base_url" => "https://morsecode.vxpipe.com/"
            }
          }}},
      speech_to_text: [providers: %{STTSession => []}]
    ]

    assert {:ok, {STTSession, config}, _settings} =
             SpeechProviderResolution.resolve_provider(
               selection,
               "tenant",
               options,
               :speech_to_text
             )

    assert config.api_key == nil
    assert String.starts_with?(config.endpoint, "wss://morsecode.vxpipe.com")
  end

  test "untrusted tenant origins fail closed without falling back to the operator origin" do
    Application.put_env(:vxpipe_providers, :morse_code_api,
      base_url: "https://morse.example.test",
      allow_http?: false
    )

    assert {:ok, selection} =
             CapabilitySelection.new(
               %{provider: "morse_code_api", model: "morse_v1"},
               :text_to_speech,
               []
             )

    options = [
      credential_source:
        {TestTenantCredentialSource,
         {self(),
          %{{"tenant", "morse_code_api", "default"} => %{"base_url" => "https://evil.example"}}}},
      text_to_speech: [providers: %{TTSSession => []}]
    ]

    assert {:error, :unsupported_text_to_speech_configuration} =
             SpeechProviderResolution.resolve_provider(
               selection,
               "tenant",
               options,
               :text_to_speech
             )
  end
end
