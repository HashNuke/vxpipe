defmodule Vxpipe.Providers.MiniMax.TTS do
  @moduledoc false
  alias Vxpipe.CallEngine.Speech.{Model, ModelLanguages}
  alias Vxpipe.Providers.MiniMax
  @voice "English_expressive_narrator"
  @enforce_keys [:api_key, :endpoint, :model, :voice, :sample_rate]
  @derive {Inspect, only: [:model, :voice, :sample_rate]}
  defstruct @enforce_keys ++ [language: nil]

  @boost %{
    "af" => "Afrikaans",
    "ar" => "Arabic",
    "bg" => "Bulgarian",
    "ca" => "Catalan",
    "cmn" => "Chinese",
    "cs" => "Czech",
    "da" => "Danish",
    "de" => "German",
    "el" => "Greek",
    "en" => "English",
    "es" => "Spanish",
    "fa" => "Persian",
    "fi" => "Finnish",
    "fil" => "Filipino",
    "fr" => "French",
    "he" => "Hebrew",
    "hi" => "Hindi",
    "hr" => "Croatian",
    "hu" => "Hungarian",
    "id" => "Indonesian",
    "it" => "Italian",
    "ja" => "Japanese",
    "ko" => "Korean",
    "ms" => "Malay",
    "nl" => "Dutch",
    "nn" => "Nynorsk",
    "no" => "Norwegian",
    "pl" => "Polish",
    "pt" => "Portuguese",
    "ro" => "Romanian",
    "ru" => "Russian",
    "sk" => "Slovak",
    "sl" => "Slovenian",
    "sv" => "Swedish",
    "ta" => "Tamil",
    "th" => "Thai",
    "tr" => "Turkish",
    "uk" => "Ukrainian",
    "vi" => "Vietnamese",
    "yue" => "Chinese,Yue",
    "zh" => "Chinese"
  }
  def languages, do: Enum.sort(Map.keys(@boost))

  def models,
    do: [Model.new("speech-2.8-turbo", "Speech 2.8 Turbo", true, Model.free_voice(@voice))]

  def valid_voice?(id),
    do:
      is_binary(id) and byte_size(id) in 1..128 and String.valid?(id) and String.trim(id) != "" and
        not Regex.match?(~r/[[:cntrl:]]/, id)

  def start_message(config),
    do: %{
      event: "task_start",
      model: config.model,
      language_boost: Map.get(@boost, config.language, "auto"),
      voice_setting: %{voice_id: config.voice},
      audio_setting: %{format: "pcm", sample_rate: config.sample_rate, channel: 1}
    }

  def new(options) when is_list(options) do
    with {:ok, public} <- public_options(Keyword.drop(options, [:api_key, :region])),
         key <- Keyword.get(options, :api_key),
         :ok <- Vxpipe.Providers.APIKeyCredential.validate("api_key", %{"api_key" => key}),
         {:ok, endpoints} <-
           MiniMax.endpoints(Keyword.get(options, :region, MiniMax.default_region())) do
      {:ok, struct!(__MODULE__, Map.merge(public, %{api_key: key, endpoint: endpoints.tts}))}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def new(_options), do: {:error, :invalid_configuration}

  def public_options(options) when is_list(options) do
    with {:ok, options} <-
           Keyword.validate(options,
             model: "speech-2.8-turbo",
             voice: @voice,
             language: nil,
             sample_rate: 16_000
           ),
         model <- Keyword.fetch!(options, :model),
         true <- Model.supported?(models(), model),
         voice when is_binary(voice) <- Keyword.fetch!(options, :voice),
         true <- valid_voice?(voice),
         code = Keyword.get(options, :language),
         true <- is_nil(code) or ModelLanguages.valid?(:tts, "minimax", model, [code]),
         rate <- Keyword.fetch!(options, :sample_rate),
         true <- rate in [16_000, 24_000] do
      {:ok,
       Map.new(ModelLanguages.option(code) ++ [model: model, voice: voice, sample_rate: rate])}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def public_options(_options), do: {:error, :invalid_configuration}

  def settings(config),
    do:
      ModelLanguages.option(config.language) ++
        [model: config.model, voice: config.voice, sample_rate: config.sample_rate]

  def validate_text(text) when is_binary(text) do
    if String.valid?(text) and String.trim(text) != "" and byte_size(text) <= 4_000 and
         String.length(text) <= 1_000, do: :ok, else: {:error, :invalid_text}
  end

  def validate_text(_text), do: {:error, :invalid_text}
end
