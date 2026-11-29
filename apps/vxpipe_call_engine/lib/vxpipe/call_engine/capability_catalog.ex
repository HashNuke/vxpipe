defmodule Vxpipe.CallEngine.CapabilityCatalog do
  @moduledoc "Closed mapping from inline capability selections to internal adapters."

  alias Vxpipe.CallEngine.CallSpec.CapabilitySelection
  alias Vxpipe.Providers.AssemblyAI.STTSession, as: AssemblyAISTTSession
  alias Vxpipe.Providers.AssemblyAI.TTSSession, as: AssemblyAITTSSession
  alias Vxpipe.Providers.Cartesia.STTSession, as: CartesiaSTTSession
  alias Vxpipe.Providers.Cartesia.TTSSession, as: CartesiaTTSSession
  alias Vxpipe.Providers.Deepgram
  alias Vxpipe.Providers.ElevenLabs.RealtimeSession
  alias Vxpipe.Providers.ElevenLabs.STTSession
  alias Vxpipe.Providers.ElevenLabs.TTSSession, as: ElevenLabsTTSSession
  alias Vxpipe.Providers.FishAudio.STTSession, as: FishAudioSTTSession
  alias Vxpipe.Providers.FishAudio.TTSSession, as: FishAudioTTSSession
  alias Vxpipe.Providers.Google.STSSession, as: GoogleSTSSession
  alias Vxpipe.Providers.Google.STTSession, as: GoogleSTTSession
  alias Vxpipe.Providers.Google.TTSSession, as: GoogleTTSSession
  alias Vxpipe.Providers.Zenmux.TTSSession, as: ZenmuxTTSSession
  alias Vxpipe.Providers.Inworld.STTSession, as: InworldSTTSession
  alias Vxpipe.Providers.Inworld.TTSSession, as: InworldTTSSession
  alias Vxpipe.Providers.MiniMax.TTSSession, as: MiniMaxTTSSession
  alias Vxpipe.Providers.Mistral.STTSession, as: MistralSTTSession
  alias Vxpipe.Providers.Mistral.TTSSession, as: MistralTTSSession
  alias Vxpipe.Providers.MorseCode.DuplexSTSSession
  alias Vxpipe.Providers.MorseCodeApi.STTSession, as: MorseCodeApiSTTSession
  alias Vxpipe.Providers.MorseCodeApi.TTSSession, as: MorseCodeApiTTSSession
  alias Vxpipe.Providers.OpenAI.GPTLive
  alias Vxpipe.Providers.Registry
  alias Vxpipe.Providers.Rime.TTSSession
  alias Vxpipe.Providers.Sarvam.STTSession, as: SarvamSTTSession
  alias Vxpipe.Providers.Sarvam.TTSSession, as: SarvamTTSSession
  alias Vxpipe.Providers.Soniox.STTSession, as: SonioxSTTSession
  alias Vxpipe.Providers.Soniox.TTSSession, as: SonioxTTSSession

  def validate(%CapabilitySelection{kind: :output_speech_to_text} = selection),
    do: validate(%{selection | kind: :speech_to_text})

  def validate(%CapabilitySelection{
        kind: :decisions,
        provider: "fixture",
        model: "fixture",
        credential_name: nil,
        options: options,
        provider_options: specific,
        languages: [],
        vad: false
      })
      when map_size(options) == 0 and map_size(specific) == 0, do: :ok

  def validate(%CapabilitySelection{kind: :decisions} = selection) do
    case adapter(selection) do
      {:ok, _module} -> :ok
      {:error, _reason} = error -> error
    end
  end

  def validate(%CapabilitySelection{kind: :model_inference, provider: provider} = selection)
      when provider in [
             "google",
             "zenmux",
             "openai",
             "inworld",
             "sarvam",
             "deepseek",
             "openrouter",
             "fireworks",
             "mistral"
           ] do
    case Vxpipe.AgentRuntime.ProviderSelection.translate(
           selection.provider,
           selection.model,
           selection.options,
           selection.provider_options
         ) do
      {:ok, _options} -> :ok
      {:error, _reason} -> {:error, :unsupported_capability}
    end
  end

  def validate(%CapabilitySelection{
        kind: :model_inference,
        provider: "fixture",
        credential_name: nil,
        options: options,
        provider_options: specific
      })
      when map_size(options) == 0 and map_size(specific) == 0, do: :ok

  def validate(%CapabilitySelection{provider_options: specific} = selection)
      when map_size(specific) == 0 do
    with {:ok, options} <- speech_options(selection) do
      validate_speech(selection, options)
    end
  end

  def validate(_selection), do: {:error, :unsupported_capability}

  def adapter(%CapabilitySelection{kind: :model_inference, provider: provider})
      when provider in [
             "google",
             "zenmux",
             "openai",
             "inworld",
             "sarvam",
             "deepseek",
             "openrouter",
             "fireworks",
             "mistral"
           ],
      do: {:ok, Vxpipe.AgentRuntime.Provider.ReqLLM}

  def adapter(
        %CapabilitySelection{
          kind: :decisions,
          languages: [],
          vad: false,
          options: options,
          provider_options: specific
        } = selection
      )
      when map_size(options) == 0 and map_size(specific) == 0 do
    with {:ok, module} <- Registry.resolve_capability(selection.provider, :decisions),
         true <- selection.model in module.models() do
      {:ok, module}
    else
      _invalid -> {:error, :unsupported_capability}
    end
  end

  def adapter(%CapabilitySelection{kind: :speech_to_text, provider: "deepgram"}),
    do: Registry.resolve_capability("deepgram", :stt)

  def adapter(%CapabilitySelection{kind: :speech_to_text, provider: "google"}),
    do: Registry.resolve_capability("google", :stt)

  def adapter(%CapabilitySelection{kind: :speech_to_text, provider: provider})
      when provider in ["assemblyai", "soniox", "cartesia", "inworld", "sarvam", "mistral"],
      do: Registry.resolve_capability(provider, :stt)

  def adapter(%CapabilitySelection{kind: :speech_to_text, provider: "fish_audio"}),
    do: Registry.resolve_capability("fish_audio", :stt)

  def adapter(%CapabilitySelection{kind: :speech_to_text, provider: "elevenlabs"}),
    do: Registry.resolve_capability("elevenlabs", :stt)

  def adapter(%CapabilitySelection{kind: :speech_to_text, provider: "morse_code_api"}),
    do: Registry.resolve_capability("morse_code_api", :stt)

  def adapter(%CapabilitySelection{kind: :text_to_speech, provider: "deepgram"}),
    do: Registry.resolve_capability("deepgram", :tts)

  def adapter(%CapabilitySelection{kind: :text_to_speech, provider: "rime"}),
    do: Registry.resolve_capability("rime", :tts)

  def adapter(%CapabilitySelection{kind: :text_to_speech, provider: "zenmux"}),
    do: Registry.resolve_capability("zenmux", :tts)

  def adapter(%CapabilitySelection{kind: :text_to_speech, provider: "google"}),
    do: Registry.resolve_capability("google", :tts)

  def adapter(%CapabilitySelection{kind: :text_to_speech, provider: provider})
      when provider in [
             "assemblyai",
             "soniox",
             "cartesia",
             "inworld",
             "sarvam",
             "mistral",
             "minimax"
           ],
      do: Registry.resolve_capability(provider, :tts)

  def adapter(%CapabilitySelection{kind: :text_to_speech, provider: "fish_audio"}),
    do: Registry.resolve_capability("fish_audio", :tts)

  def adapter(%CapabilitySelection{kind: :text_to_speech, provider: "elevenlabs"}),
    do: Registry.resolve_capability("elevenlabs", :tts)

  def adapter(%CapabilitySelection{kind: :text_to_speech, provider: "morse_code_api"}),
    do: Registry.resolve_capability("morse_code_api", :tts)

  def adapter(%CapabilitySelection{kind: :speech_to_text, provider: "morse"}),
    do: Registry.resolve_capability("morse", :stt)

  def adapter(%CapabilitySelection{kind: :speech_to_speech, provider: "deepgram"}),
    do: Registry.resolve_capability("deepgram", :sts)

  def adapter(%CapabilitySelection{kind: :speech_to_speech, provider: "google"}),
    do: Registry.resolve_capability("google", :sts)

  def adapter(%CapabilitySelection{kind: :speech_to_speech, provider: "elevenlabs"}),
    do: Registry.resolve_capability("elevenlabs", :sts)

  def adapter(%CapabilitySelection{kind: :speech_to_speech, provider: "rime"}),
    do: Registry.resolve_capability("rime", :sts)

  def adapter(%CapabilitySelection{kind: :speech_to_speech, provider: "openai"}),
    do: Registry.resolve_capability("openai", :sts)

  def adapter(%CapabilitySelection{
        kind: :speech_to_speech,
        provider: "morse",
        model: "morse-duplex"
      }),
      do: {:ok, DuplexSTSSession}

  def adapter(%CapabilitySelection{kind: :speech_to_speech, provider: "morse"}),
    do: Registry.resolve_capability("morse", :sts)

  def adapter(%CapabilitySelection{kind: :output_speech_to_text} = selection),
    do: adapter(%{selection | kind: :speech_to_text})

  def adapter(%CapabilitySelection{kind: :text_to_speech, provider: "morse"}),
    do: Registry.resolve_capability("morse", :tts)

  def adapter(_selection), do: {:error, :unsupported_capability}

  def credential_required?(%CapabilitySelection{provider: provider}),
    do: provider not in ["fixture", "morse"]

  defdelegate speech_options(selection), to: Vxpipe.CallEngine.CapabilityCatalog.SpeechOptions

  defp validate_speech(%{provider: "assemblyai", kind: :text_to_speech}, options),
    do: validate_provider(AssemblyAITTSSession, options)

  defp validate_speech(%{provider: "assemblyai", kind: :speech_to_text}, options),
    do: validate_provider(AssemblyAISTTSession, options)

  defp validate_speech(%{provider: "sarvam", kind: :text_to_speech}, options),
    do: validate_provider(SarvamTTSSession, options)

  defp validate_speech(%{provider: "sarvam", kind: :speech_to_text}, options),
    do: validate_provider(SarvamSTTSession, options)

  defp validate_speech(%{provider: "inworld", kind: :text_to_speech}, options),
    do: validate_provider(InworldTTSSession, options)

  defp validate_speech(%{provider: "inworld", kind: :speech_to_text}, options),
    do: validate_provider(InworldSTTSession, options)

  defp validate_speech(%{provider: "morse", credential_name: nil, kind: kind}, options)
       when kind in [:speech_to_text, :output_speech_to_text] do
    validate_provider(Vxpipe.Providers.MorseCode.STTSession, options)
  end

  defp validate_speech(
         %{
           provider: "morse",
           credential_name: nil,
           kind: :speech_to_speech,
           model: "morse-duplex"
         },
         options
       ) do
    validate_provider(DuplexSTSSession, options)
  end

  defp validate_speech(
         %{provider: "morse", credential_name: nil, kind: :speech_to_speech},
         options
       ) do
    validate_provider(Vxpipe.Providers.MorseCode.STSSession, options)
  end

  defp validate_speech(%{provider: "morse", credential_name: nil, kind: :text_to_speech}, options) do
    validate_provider(Vxpipe.Providers.MorseCode.TTSSession, options)
  end

  defp validate_speech(%{provider: "deepgram", kind: :speech_to_text}, options),
    do: Deepgram.Flux.validate_options(options)

  defp validate_speech(%{provider: "google", kind: :speech_to_text}, options),
    do: validate_provider(GoogleSTTSession, options)

  defp validate_speech(%{provider: "soniox", kind: :speech_to_text}, options),
    do: validate_provider(SonioxSTTSession, options)

  defp validate_speech(%{provider: "mistral", kind: :speech_to_text}, options),
    do: validate_provider(MistralSTTSession, options)

  defp validate_speech(%{provider: "cartesia", kind: :speech_to_text}, options),
    do: validate_provider(CartesiaSTTSession, options)

  defp validate_speech(%{provider: "fish_audio", kind: :speech_to_text}, options),
    do: validate_provider(FishAudioSTTSession, options)

  defp validate_speech(%{provider: "elevenlabs", kind: :speech_to_text}, options),
    do: validate_provider(STTSession, options)

  defp validate_speech(%{provider: "deepgram", kind: :text_to_speech}, options),
    do: validate_provider(Deepgram.TTSSession, options)

  defp validate_speech(%{provider: "rime", kind: :text_to_speech}, options),
    do: validate_provider(TTSSession, options)

  defp validate_speech(%{provider: "zenmux", kind: :text_to_speech}, options),
    do: validate_provider(ZenmuxTTSSession, options)

  defp validate_speech(%{provider: "google", kind: :text_to_speech}, options),
    do: validate_provider(GoogleTTSSession, options)

  defp validate_speech(%{provider: "soniox", kind: :text_to_speech}, options),
    do: validate_provider(SonioxTTSSession, options)

  defp validate_speech(%{provider: "mistral", kind: :text_to_speech}, options),
    do: validate_provider(MistralTTSSession, options)

  defp validate_speech(%{provider: "minimax", kind: :text_to_speech}, options),
    do: validate_provider(MiniMaxTTSSession, options)

  defp validate_speech(%{provider: "cartesia", kind: :text_to_speech}, options),
    do: validate_provider(CartesiaTTSSession, options)

  defp validate_speech(%{provider: "fish_audio", kind: :text_to_speech}, options),
    do: validate_provider(FishAudioTTSSession, options)

  defp validate_speech(%{provider: "elevenlabs", kind: :text_to_speech}, options),
    do: validate_provider(ElevenLabsTTSSession, options)

  defp validate_speech(%{provider: "morse_code_api", kind: :text_to_speech}, options),
    do: validate_provider(MorseCodeApiTTSSession, options)

  defp validate_speech(%{provider: "morse_code_api", kind: :speech_to_text}, options),
    do: validate_provider(MorseCodeApiSTTSession, options)

  defp validate_speech(%{provider: "openai", kind: :speech_to_speech}, options) do
    case GPTLive.public_options(options) do
      {:ok, _public} -> :ok
      {:error, _reason} -> {:error, :unsupported_capability}
    end
  end

  defp validate_speech(%{provider: "google", kind: :speech_to_speech}, options),
    do: validate_provider(GoogleSTSSession, options)

  defp validate_speech(%{provider: "elevenlabs", kind: :speech_to_speech}, options),
    do: validate_provider(RealtimeSession, options)

  defp validate_speech(_selection, _options), do: {:error, :unsupported_capability}

  defp validate_provider(provider, options) do
    case provider.configure(options) do
      {:ok, _descriptor} -> :ok
      {:error, _reason} -> {:error, :unsupported_capability}
    end
  end
end
