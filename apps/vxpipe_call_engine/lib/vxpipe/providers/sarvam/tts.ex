defmodule Vxpipe.Providers.Sarvam.TTS do
  @moduledoc false
  alias Vxpipe.CallEngine.Speech.ModelLanguages

  @endpoint "wss://api.sarvam.ai/text-to-speech/ws"
  @enforce_keys [:api_key, :model, :voice, :sample_rate]
  @derive {Inspect, only: [:model, :voice, :sample_rate]}
  defstruct @enforce_keys ++ [language: "en-IN", endpoint: @endpoint]

  alias Vxpipe.CallEngine.Speech.Model

  def models,
    do: [
      Model.new("bulbul:v4-flash", "Bulbul v4 Flash", true, Model.free_voice("shubh_enhi_ads"))
    ]

  def new(options) when is_list(options) do
    with {:ok, public} <- public_options(Keyword.drop(options, [:api_key])),
         key <- Keyword.get(options, :api_key),
         :ok <- Vxpipe.Providers.APIKeyCredential.validate("api_key", %{"api_key" => key}) do
      {:ok, struct(__MODULE__, Map.put(public, :api_key, key))}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def new(_options), do: {:error, :invalid_configuration}

  def public_options(options) when is_list(options) do
    with {:ok, options} <-
           Keyword.validate(options,
             model: "bulbul:v4-flash",
             voice: "shubh_enhi_ads",
             language: "en-IN",
             sample_rate: 16_000
           ),
         model <- Keyword.fetch!(options, :model),
         true <- Model.supported?(models(), model),
         voice when is_binary(voice) <- Keyword.fetch!(options, :voice),
         true <- Vxpipe.Providers.Sarvam.Voices.valid?(voice),
         code = Keyword.get(options, :language),
         true <- ModelLanguages.valid?(:tts, "sarvam", model, [code]),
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
    if String.valid?(text) and String.trim(text) != "" and byte_size(text) <= 32_000,
      do: :ok,
      else: {:error, :invalid_text}
  end

  def validate_text(_text), do: {:error, :invalid_text}

  def connection_options(config) do
    query = URI.encode_query(%{model: config.model, send_completion_event: true})
    %{url: config.endpoint <> "?" <> query, headers: [{"api-subscription-key", config.api_key}]}
  end

  def frames(config, text) do
    language = if config.language == "or-IN", do: "od-IN", else: config.language

    first = %{
      type: "config",
      data: %{
        language_code: language,
        speaker: config.voice,
        output_audio_codec: "linear16",
        speech_sample_rate: Integer.to_string(config.sample_rate)
      }
    }

    chunks =
      text
      |> String.codepoints()
      |> Enum.chunk_every(2500)
      |> Enum.map(&%{type: "text", data: %{text: Enum.join(&1)}})

    [first | chunks] ++ [%{type: "flush"}]
  end
end
