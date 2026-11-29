defmodule Vxpipe.CallEngine.CapabilityCatalog.SpeechOptions do
  @moduledoc false

  alias Vxpipe.CallEngine.CallSpec.CapabilitySelection
  alias Vxpipe.Providers.AssemblyAI.STT, as: AssemblyAISTT
  alias Vxpipe.Providers.AssemblyAI.TTS, as: AssemblyAITTS
  alias Vxpipe.Providers.Cartesia.STT, as: CartesiaSTT
  alias Vxpipe.Providers.Cartesia.TTS, as: CartesiaTTS
  alias Vxpipe.Providers.Deepgram
  alias Vxpipe.Providers.ElevenLabs.RealtimeSession
  alias Vxpipe.Providers.ElevenLabs.Scribe
  alias Vxpipe.Providers.ElevenLabs.TTS, as: ElevenLabsTTS
  alias Vxpipe.Providers.FishAudio.STT, as: FishAudioSTT
  alias Vxpipe.Providers.FishAudio.TTS, as: FishAudioTTS
  alias Vxpipe.Providers.Google.STS, as: GoogleSTS
  alias Vxpipe.Providers.Google.STT, as: GoogleSTT
  alias Vxpipe.Providers.Google.TTS, as: GoogleTTS
  alias Vxpipe.Providers.Inworld.STT, as: InworldSTT
  alias Vxpipe.Providers.Inworld.TTS, as: InworldTTS
  alias Vxpipe.Providers.MiniMax.TTS, as: MiniMaxTTS
  alias Vxpipe.Providers.Mistral.STT, as: MistralSTT
  alias Vxpipe.Providers.Mistral.TTS, as: MistralTTS
  alias Vxpipe.Providers.MorseCodeApi.STT, as: MorseCodeApiSTT
  alias Vxpipe.Providers.MorseCodeApi.TTS, as: MorseCodeApiTTS
  alias Vxpipe.Providers.OpenAI.GPTLive
  alias Vxpipe.Providers.Rime.TTS
  alias Vxpipe.Providers.Sarvam.STT, as: SarvamSTT
  alias Vxpipe.Providers.Sarvam.TTS, as: SarvamTTS
  alias Vxpipe.Providers.Soniox.STT, as: SonioxSTT
  alias Vxpipe.Providers.Soniox.TTS, as: SonioxTTS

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

  def speech_options(%CapabilitySelection{
        provider: "fish_audio",
        kind: :speech_to_text,
        model: model,
        options: input
      }) do
    with {:ok, options} <- normalize(input, [:encoding, :sample_rate]),
         {:ok, public} <- FishAudioSTT.public_options(Keyword.put(options, :model, model)) do
      {:ok, [model: public.model, encoding: public.encoding, sample_rate: public.sample_rate]}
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
        provider: "zenmux",
        kind: :text_to_speech,
        model: model,
        languages: [],
        options: input
      }) do
    with {:ok, options} <- normalize(input, [:voice]),
         {:ok, public} <-
           Vxpipe.Providers.Zenmux.TTS.public_options(Keyword.put(options, :model, model)) do
      {:ok, [model: public.model, voice: public.voice]}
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
          provider: "fish_audio",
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
           FishAudioTTS.public_options(language ++ Keyword.put(options, :model, model)) do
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
