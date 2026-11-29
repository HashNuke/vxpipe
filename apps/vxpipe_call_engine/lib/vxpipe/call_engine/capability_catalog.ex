defmodule Vxpipe.CallEngine.CapabilityCatalog do
  @moduledoc "Closed mapping from inline capability selections to internal adapters."

  alias Vxpipe.CallEngine.CallSpec.CapabilitySelection
  alias Vxpipe.Providers.Deepgram
  alias Vxpipe.Providers.Google.TTS, as: GoogleTTS
  alias Vxpipe.Providers.Google.TTSSession, as: GoogleTTSSession
  alias Vxpipe.Providers.Google.STT, as: GoogleSTT
  alias Vxpipe.Providers.Google.STTSession, as: GoogleSTTSession
  alias Vxpipe.Providers.Google.STS, as: GoogleSTS
  alias Vxpipe.Providers.Google.STSSession, as: GoogleSTSSession
  alias Vxpipe.Providers.Soniox.TTS, as: SonioxTTS
  alias Vxpipe.Providers.Inworld.TTS, as: InworldTTS
  alias Vxpipe.Providers.Inworld.TTSSession, as: InworldTTSSession
  alias Vxpipe.Providers.Inworld.STT, as: InworldSTT
  alias Vxpipe.Providers.Inworld.STTSession, as: InworldSTTSession
  alias Vxpipe.Providers.Sarvam.TTS, as: SarvamTTS
  alias Vxpipe.Providers.Sarvam.TTSSession, as: SarvamTTSSession
  alias Vxpipe.Providers.Sarvam.STT, as: SarvamSTT
  alias Vxpipe.Providers.Sarvam.STTSession, as: SarvamSTTSession
  alias Vxpipe.Providers.AssemblyAI.TTS, as: AssemblyAITTS
  alias Vxpipe.Providers.AssemblyAI.TTSSession, as: AssemblyAITTSSession
  alias Vxpipe.Providers.AssemblyAI.STT, as: AssemblyAISTT
  alias Vxpipe.Providers.AssemblyAI.STTSession, as: AssemblyAISTTSession
  alias Vxpipe.Providers.Cartesia.TTS, as: CartesiaTTS
  alias Vxpipe.Providers.Soniox.TTSSession, as: SonioxTTSSession
  alias Vxpipe.Providers.MiniMax.TTS, as: MiniMaxTTS
  alias Vxpipe.Providers.MiniMax.TTSSession, as: MiniMaxTTSSession
  alias Vxpipe.Providers.Cartesia.TTSSession, as: CartesiaTTSSession
  alias Vxpipe.Providers.Soniox.STT, as: SonioxSTT
  alias Vxpipe.Providers.Cartesia.STT, as: CartesiaSTT
  alias Vxpipe.Providers.Soniox.STTSession, as: SonioxSTTSession
  alias Vxpipe.Providers.Mistral.TTS, as: MistralTTS
  alias Vxpipe.Providers.Mistral.TTSSession, as: MistralTTSSession
  alias Vxpipe.Providers.Mistral.STT, as: MistralSTT
  alias Vxpipe.Providers.Mistral.STTSession, as: MistralSTTSession
  alias Vxpipe.Providers.Cartesia.STTSession, as: CartesiaSTTSession
  alias Vxpipe.Providers.ElevenLabs.TTS, as: ElevenLabsTTS
  alias Vxpipe.Providers.ElevenLabs.TTSSession, as: ElevenLabsTTSSession
  alias Vxpipe.Providers.MorseCodeApi.TTS, as: MorseCodeApiTTS
  alias Vxpipe.Providers.MorseCodeApi.TTSSession, as: MorseCodeApiTTSSession
  alias Vxpipe.Providers.MorseCodeApi.STT, as: MorseCodeApiSTT
  alias Vxpipe.Providers.MorseCodeApi.STTSession, as: MorseCodeApiSTTSession
  alias Vxpipe.Providers.ElevenLabs.{Scribe, STTSession}
  alias Vxpipe.Providers.ElevenLabs.RealtimeSession
  alias Vxpipe.Providers.Rime.{TTS, TTSSession}
  alias Vxpipe.Providers.Registry
  alias Vxpipe.Providers.MorseCode.DuplexSTSSession
  alias Vxpipe.Providers.OpenAI.GPTLive

  @morse_keys [
    :amplitude,
    :detection_threshold,
    :end_gap_units,
    :frequency_hz,
    :frequency_tolerance_hz,
    :maximum_audio_bytes,
    :maximum_text_bytes,
    :maximum_utterance_ms,
    :sample_rate,
    :unit_duration_ms,
    :window_duration_ms
  ]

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

  def adapter(%CapabilitySelection{kind: :speech_to_text, provider: "elevenlabs"}),
    do: Registry.resolve_capability("elevenlabs", :stt)

  def adapter(%CapabilitySelection{kind: :speech_to_text, provider: "morse_code_api"}),
    do: Registry.resolve_capability("morse_code_api", :stt)

  def adapter(%CapabilitySelection{kind: :text_to_speech, provider: "deepgram"}),
    do: Registry.resolve_capability("deepgram", :tts)

  def adapter(%CapabilitySelection{kind: :text_to_speech, provider: "rime"}),
    do: Registry.resolve_capability("rime", :tts)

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

  def speech_options(
        %CapabilitySelection{
          provider: "assemblyai",
          kind: :text_to_speech,
          model: model,
          options: input
        } = selection
      ) do
    language =
      Vxpipe.CallEngine.Speech.ModelLanguages.option(
        List.first(CapabilitySelection.languages(selection))
      )

    with {:ok, options} <- normalize(input, [:voice, :sample_rate]),
         {:ok, public} <-
           AssemblyAITTS.public_options(language ++ Keyword.put(options, :model, model)) do
      {:ok,
       language ++ [model: public.model, voice: public.voice, sample_rate: public.sample_rate]}
    end
  end

  def speech_options(
        %CapabilitySelection{provider: "assemblyai", kind: :speech_to_text} = selection
      ) do
    with {:ok, options} <- normalize(selection.options, [:encoding, :sample_rate]),
         {:ok, public} <-
           AssemblyAISTT.public_options(
             options ++
               [
                 model: selection.model,
                 language_codes: CapabilitySelection.languages(selection),
                 mode: if(CapabilitySelection.vad?(selection), do: :manual, else: :automatic)
               ]
           ) do
      {:ok, Map.to_list(public)}
    end
  end

  def speech_options(
        %CapabilitySelection{
          provider: "sarvam",
          kind: :text_to_speech,
          model: model,
          options: input
        } = selection
      ) do
    language =
      Vxpipe.CallEngine.Speech.ModelLanguages.option(
        List.first(CapabilitySelection.languages(selection))
      )

    with {:ok, options} <- normalize(input, [:voice, :sample_rate]),
         {:ok, public} <-
           SarvamTTS.public_options(language ++ Keyword.put(options, :model, model)) do
      {:ok,
       language ++ [model: public.model, voice: public.voice, sample_rate: public.sample_rate]}
    end
  end

  def speech_options(
        %CapabilitySelection{
          provider: "sarvam",
          kind: :speech_to_text,
          model: model,
          options: input
        } = selection
      ) do
    with {:ok, options} <- normalize(input, [:encoding, :sample_rate]),
         {:ok, public} <-
           SarvamSTT.public_options(
             [
               turn_detection: if(Map.get(selection, :vad, false), do: :manual, else: :automatic),
               language: List.first(CapabilitySelection.languages(selection)),
               model: model
             ] ++
               options
           ) do
      {:ok, Map.to_list(public)}
    end
  end

  def speech_options(
        %CapabilitySelection{
          provider: "inworld",
          kind: :text_to_speech,
          model: model,
          options: input
        } = selection
      ) do
    language =
      Vxpipe.CallEngine.Speech.ModelLanguages.option(
        List.first(CapabilitySelection.languages(selection))
      )

    with {:ok, options} <- normalize(input, [:voice, :sample_rate]),
         {:ok, public} <-
           InworldTTS.public_options(language ++ Keyword.put(options, :model, model)) do
      {:ok,
       language ++ [model: public.model, voice: public.voice, sample_rate: public.sample_rate]}
    end
  end

  def speech_options(
        %CapabilitySelection{
          provider: "inworld",
          kind: :speech_to_text,
          model: model,
          options: input
        } = selection
      ) do
    with {:ok, options} <- normalize(input, [:encoding, :sample_rate]),
         {:ok, public} <-
           InworldSTT.public_options(
             [
               turn_detection: if(Map.get(selection, :vad, false), do: :manual, else: :automatic),
               language: List.first(CapabilitySelection.languages(selection)),
               model: model
             ] ++
               options
           ) do
      {:ok, Map.to_list(public)}
    end
  end

  def speech_options(%CapabilitySelection{kind: :output_speech_to_text} = selection),
    do: speech_options(selection |> Map.delete(:vad) |> Map.put(:kind, :speech_to_text))

  def speech_options(
        %CapabilitySelection{
          provider: "deepgram",
          kind: kind,
          model: model,
          options: input
        } = selection
      ) do
    Deepgram.Speech.selection_options(
      kind,
      model,
      input,
      CapabilitySelection.languages(selection)
    )
  end

  def speech_options(
        %CapabilitySelection{
          provider: "google",
          kind: :speech_to_text,
          model: "gemini-3.5-transcribe-live",
          options: input
        } = selection
      ) do
    languages = GoogleSTT.settings_options(CapabilitySelection.languages(selection))

    with {:ok, options} <- normalize(input, [:encoding, :sample_rate]),
         {:ok, public} <-
           GoogleSTT.public_options(
             languages ++ Keyword.put(options, :model, "gemini-3.5-transcribe-live")
           ) do
      {:ok,
       languages ++
         [model: public.model, encoding: public.encoding, sample_rate: public.sample_rate]}
    end
  end

  def speech_options(
        %CapabilitySelection{
          provider: "rime",
          kind: :text_to_speech,
          model: "coda",
          options: input
        } = selection
      ) do
    language =
      Vxpipe.CallEngine.Speech.ModelLanguages.option(
        List.first(CapabilitySelection.languages(selection))
      )

    with {:ok, options} <- normalize(input, [:speaker, :sample_rate]),
         {:ok, public} <- TTS.public_options(language ++ Keyword.put(options, :model, "coda")) do
      {:ok,
       language ++ [model: public.model, speaker: public.speaker, sample_rate: public.sample_rate]}
    end
  end

  def speech_options(
        %CapabilitySelection{
          provider: "mistral",
          kind: :speech_to_text,
          model: model,
          options: input
        } = selection
      ) do
    language = List.first(CapabilitySelection.languages(selection))

    with {:ok, options} <- normalize(input, [:encoding, :sample_rate]),
         {:ok, public} <-
           MistralSTT.public_options(Keyword.merge(options, model: model, language: language)) do
      {:ok,
       [
         language: public.language,
         model: public.model,
         encoding: public.encoding,
         sample_rate: public.sample_rate
       ]}
    end
  end

  def speech_options(
        %CapabilitySelection{
          provider: "soniox",
          kind: :speech_to_text,
          model: model,
          options: input
        } = selection
      ) do
    with {:ok, options} <- normalize(input, [:encoding, :sample_rate]),
         {:ok, public} <-
           SonioxSTT.public_options(
             [languages: CapabilitySelection.languages(selection), model: model] ++ options
           ) do
      {:ok, Map.to_list(public)}
    end
  end

  def speech_options(
        %CapabilitySelection{
          provider: "cartesia",
          kind: :speech_to_text,
          model: model,
          options: input
        } = selection
      ) do
    with {:ok, options} <- normalize(input, [:encoding, :sample_rate]),
         {:ok, public} <-
           CartesiaSTT.public_options(
             [model: model, languages: CapabilitySelection.languages(selection)] ++ options
           ) do
      {:ok, CartesiaSTT.settings_options(public)}
    end
  end

  def speech_options(
        %CapabilitySelection{
          provider: "elevenlabs",
          kind: :speech_to_text,
          model: model,
          options: input
        } = selection
      ) do
    strategy = if Map.has_key?(selection, :vad), do: :vad, else: :manual

    {input, secondary} =
      case CapabilitySelection.languages(selection) do
        [primary | secondary] -> {Map.put(input, "language_code", primary), secondary}
        [] -> {input, []}
      end

    with {:ok, options} <- normalize(input, [:language_code]),
         {:ok, public} <-
           Scribe.public_options(
             Keyword.merge(options,
               model: model,
               commit_strategy: strategy,
               secondary_languages: secondary
             )
           ) do
      {:ok,
       [
         model: public.model,
         encoding: public.encoding,
         sample_rate: public.sample_rate,
         language_code: public.language_code,
         secondary_languages: public.secondary_languages,
         commit_strategy: public.commit_strategy
       ]}
    end
  end

  def speech_options(
        %CapabilitySelection{
          provider: "google",
          kind: :text_to_speech,
          model: "gemini-3.1-flash-tts-preview",
          options: input
        } = selection
      ) do
    language =
      Vxpipe.CallEngine.Speech.ModelLanguages.option(
        List.first(CapabilitySelection.languages(selection))
      )

    with {:ok, options} <- normalize(input, [:voice]),
         {:ok, public} <-
           GoogleTTS.public_options(
             language ++ Keyword.put(options, :model, "gemini-3.1-flash-tts-preview")
           ) do
      {:ok, language ++ [model: public.model, voice: public.voice]}
    end
  end

  def speech_options(%CapabilitySelection{
        provider: "mistral",
        kind: :text_to_speech,
        model: model,
        options: input
      }) do
    with {:ok, options} <- normalize(input, [:voice, :sample_rate]),
         {:ok, public} <- MistralTTS.public_options(Keyword.put(options, :model, model)) do
      {:ok, [model: public.model, voice: public.voice, sample_rate: public.sample_rate]}
    end
  end

  def speech_options(
        %CapabilitySelection{
          provider: "soniox",
          kind: :text_to_speech,
          model: model,
          options: input
        } = selection
      ) do
    language =
      Vxpipe.CallEngine.Speech.ModelLanguages.option(
        List.first(CapabilitySelection.languages(selection))
      )

    with {:ok, options} <- normalize(input, [:voice, :sample_rate]),
         {:ok, public} <-
           SonioxTTS.public_options(language ++ Keyword.put(options, :model, model)) do
      {:ok,
       language ++ [model: public.model, voice: public.voice, sample_rate: public.sample_rate]}
    end
  end

  def speech_options(
        %CapabilitySelection{
          provider: provider,
          kind: :text_to_speech,
          model: model,
          options: input
        } = selection
      )
      when provider in ["minimax", "cartesia"] do
    adapter = if provider == "minimax", do: MiniMaxTTS, else: CartesiaTTS

    language =
      Vxpipe.CallEngine.Speech.ModelLanguages.option(
        List.first(CapabilitySelection.languages(selection))
      )

    with {:ok, options} <- normalize(input, [:voice, :sample_rate]),
         {:ok, public} <-
           adapter.public_options(language ++ Keyword.put(options, :model, model)) do
      {:ok,
       language ++ [model: public.model, voice: public.voice, sample_rate: public.sample_rate]}
    end
  end

  def speech_options(
        %CapabilitySelection{
          provider: "elevenlabs",
          kind: :text_to_speech,
          model: model,
          options: input
        } = selection
      ) do
    language =
      Vxpipe.CallEngine.Speech.ModelLanguages.option(
        List.first(CapabilitySelection.languages(selection))
      )

    with {:ok, options} <- normalize(input, [:voice, :sample_rate]),
         {:ok, public} <-
           ElevenLabsTTS.public_options(language ++ Keyword.put(options, :model, model)) do
      {:ok,
       language ++ [model: public.model, voice: public.voice, sample_rate: public.sample_rate]}
    end
  end

  def speech_options(%CapabilitySelection{
        provider: "morse_code_api",
        kind: :text_to_speech,
        model: model,
        options: input
      }) do
    with {:ok, options} <- normalize(input, [:voice, :sample_rate]),
         {:ok, public} <- MorseCodeApiTTS.public_options(Keyword.put(options, :model, model)) do
      {:ok, [model: public.model, voice: public.voice, sample_rate: public.sample_rate]}
    end
  end

  def speech_options(%CapabilitySelection{
        provider: "morse_code_api",
        kind: :speech_to_text,
        model: model,
        options: input
      }) do
    with {:ok, options} <- normalize(input, [:encoding, :sample_rate]),
         {:ok, public} <- MorseCodeApiSTT.public_options(Keyword.put(options, :model, model)) do
      {:ok, [model: public.model, encoding: public.encoding, sample_rate: public.sample_rate]}
    end
  end

  def speech_options(
        %CapabilitySelection{
          kind: :speech_to_speech,
          provider: "elevenlabs",
          model: model,
          options: input
        } = selection
      ) do
    language =
      Vxpipe.Providers.ElevenLabs.Realtime.language_options(
        List.first(CapabilitySelection.languages(selection))
      )

    with {:ok, options} <- normalize(input, [:voice, :turn_control]),
         {:ok, descriptor} <-
           RealtimeSession.configure(language ++ Keyword.put(options, :model, model)) do
      public = descriptor.settings

      {:ok,
       language ++ [model: public.model, voice: public.voice, turn_control: public.turn_control]}
    end
  end

  def speech_options(%CapabilitySelection{
        kind: :speech_to_speech,
        provider: "google",
        model: "gemini-3.8-live",
        options: input
      }) do
    with {:ok, options} <- normalize(input, [:voice, :turn_control]),
         {:ok, public} <-
           GoogleSTS.public_options(Keyword.put(options, :model, "gemini-3.8-live")) do
      {:ok, [model: public.model, voice: public.voice, turn_control: public.turn_control]}
    end
  end

  def speech_options(%CapabilitySelection{
        kind: :speech_to_speech,
        provider: "openai",
        model: "gpt-live-1",
        options: input
      }) do
    with {:ok, options} <- normalize(input, [:voice, :backend_model]),
         {:ok, public} <- GPTLive.public_options(Keyword.put(options, :model, "gpt-live-1")) do
      {:ok, [model: public.model, voice: public.voice, backend_model: public.backend_model]}
    end
  end

  def speech_options(%CapabilitySelection{
        kind: :speech_to_speech,
        provider: "morse",
        model: "morse-duplex",
        options: input
      }) do
    with {:ok, options} <- normalize(input, @morse_keys ++ [:output_transcript]),
         :ok <- validate_output_transcript(options) do
      {:ok, options}
    end
  end

  def speech_options(%CapabilitySelection{
        kind: :speech_to_speech,
        provider: "morse",
        model: "morse",
        options: input
      }) do
    with {:ok, options} <- normalize(input, @morse_keys ++ [:turn_control, :output_transcript]),
         :ok <- validate_turn_control(options),
         :ok <- validate_output_transcript(options) do
      {:ok, options}
    end
  end

  def speech_options(%CapabilitySelection{provider: "morse", model: "morse", options: input}),
    do: normalize(input, @morse_keys)

  def speech_options(%CapabilitySelection{kind: kind, provider: "morse"})
      when kind in [:speech_to_speech, :output_speech_to_text] do
    {:error, :unsupported_capability}
  end

  def speech_options(_selection), do: {:error, :unsupported_capability}

  defp validate_output_transcript(options) do
    case Keyword.fetch(options, :output_transcript) do
      {:ok, value} when is_boolean(value) -> :ok
      {:ok, _value} -> {:error, :unsupported_capability}
      :error -> :ok
    end
  end

  defp validate_turn_control(options) do
    case Keyword.fetch(options, :turn_control) do
      {:ok, mode} when mode in ["provider", "external", "hybrid"] -> :ok
      {:ok, _mode} -> {:error, :unsupported_capability}
      :error -> :ok
    end
  end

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

  defp validate_speech(%{provider: "elevenlabs", kind: :speech_to_text}, options),
    do: validate_provider(STTSession, options)

  defp validate_speech(%{provider: "deepgram", kind: :text_to_speech}, options),
    do: validate_provider(Deepgram.TTSSession, options)

  defp validate_speech(%{provider: "rime", kind: :text_to_speech}, options),
    do: validate_provider(TTSSession, options)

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

  defp normalize(input, allowed) when is_map(input) do
    Enum.reduce_while(input, {:ok, []}, fn {key, value}, {:ok, acc} ->
      case Enum.find(allowed, &(Atom.to_string(&1) == key)) do
        nil -> {:halt, {:error, :unsupported_capability}}
        key -> {:cont, {:ok, [{key, value} | acc]}}
      end
    end)
  end

  defp normalize(_input, _allowed), do: {:error, :unsupported_capability}
end
