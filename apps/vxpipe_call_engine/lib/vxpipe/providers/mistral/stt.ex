defmodule Vxpipe.Providers.Mistral.STT do
  @moduledoc false
  @endpoint "wss://api.mistral.ai/v1/audio/transcriptions/realtime"
  @enforce_keys [:api_key, :model, :encoding, :sample_rate]
  @derive {Inspect, only: [:model, :encoding, :sample_rate]}
  defstruct @enforce_keys ++ [endpoint: @endpoint, language: nil]

  alias Vxpipe.CallEngine.Speech.Model

  def models do
    [
      Model.new(
        "voxtral-mini-transcribe-realtime-3-0",
        "Voxtral Mini Transcribe Realtime 3 (preview)",
        true
      )
    ]
  end

  def new(options) when is_list(options) do
    with true <- Keyword.keyword?(options),
         {:ok, public} <- public_options(Keyword.drop(options, [:api_key])),
         key <- Keyword.get(options, :api_key),
         :ok <- Vxpipe.Providers.APIKeyCredential.validate("api_key", %{"api_key" => key}) do
      {:ok, struct(__MODULE__, Map.put(public, :api_key, key))}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def new(_options), do: {:error, :invalid_configuration}

  def public_options(options) when is_list(options) do
    with true <- Keyword.keyword?(options),
         true <- length(options) == length(Enum.uniq(Keyword.keys(options))),
         {:ok, options} <-
           Keyword.validate(options,
             model: "voxtral-mini-transcribe-realtime-3-0",
             encoding: :linear16,
             sample_rate: 16_000,
             language: nil
           ),
         model <- Keyword.fetch!(options, :model),
         true <- Model.supported?(models(), model),
         language = options[:language],
         true <- language in [nil, "en", "fr"],
         :linear16 <- Keyword.fetch!(options, :encoding),
         16_000 <- Keyword.fetch!(options, :sample_rate) do
      {:ok, %{model: model, encoding: :linear16, sample_rate: 16_000, language: language}}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def public_options(_options), do: {:error, :invalid_configuration}

  def connection_options(%__MODULE__{} = config) do
    %{
      url: config.endpoint <> "?" <> URI.encode_query(model: config.model),
      headers: [{"authorization", "Bearer " <> config.api_key}]
    }
  end

  def session_settings(config) do
    %{
      "audio_format" => %{"encoding" => "pcm_s16le", "sample_rate" => 16_000},
      "turn_detection" => %{},
      "target_streaming_delay_ms" => 480
    }
    |> Vxpipe.CallEngine.Speech.ModelLanguages.put("language", config.language)
  end

  def acknowledged?(config, %{"turn_detection" => detection} = settings) when is_map(detection) do
    expected = session_settings(config)

    Enum.all?(Map.delete(expected, "turn_detection"), fn {k, v} -> settings[k] == v end) and
      settings["language"] == config.language
  end

  def acknowledged?(_, _), do: false

  def validate_audio(audio)
      when is_binary(audio) and byte_size(audio) in 1..32_000 and rem(byte_size(audio), 2) == 0,
      do: :ok

  def validate_audio(_audio), do: {:error, :invalid_audio}
end
