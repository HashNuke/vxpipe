defmodule Vxpipe.Providers.FishAudio.TTS do
  @moduledoc false
  alias Vxpipe.CallEngine.Speech.ModelLanguages

  @endpoint "wss://api.fish.audio/v1/tts/live"
  @voice "9a9cf47702da476aa4629e2506d4a857"
  @enforce_keys [:api_key, :model, :voice, :sample_rate]
  @derive {Inspect, only: [:model, :voice, :sample_rate]}
  defstruct @enforce_keys ++ [endpoint: @endpoint, language: nil]

  alias Vxpipe.CallEngine.Speech.Model

  def models do
    [Model.new("s2.1-pro", "S2.1-Pro", true, Model.free_voice(@voice))]
  end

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
             model: "s2.1-pro",
             voice: @voice,
             language: nil,
             sample_rate: 16_000
           ),
         model <- Keyword.fetch!(options, :model),
         true <- Model.supported?(models(), model),
         voice when is_binary(voice) <- Keyword.fetch!(options, :voice),
         true <- Regex.match?(~r/\A[0-9a-f]{32}\z/, voice),
         code = Keyword.get(options, :language),
         true <- is_nil(code) or ModelLanguages.valid?(:tts, "fish_audio", model, [code]),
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

  def messages(config, text) do
    request = %{
      text: "",
      reference_id: config.voice,
      format: "pcm",
      sample_rate: config.sample_rate
    }

    chunks =
      text
      |> String.graphemes()
      |> Enum.chunk_every(256)
      |> Enum.map(&%{event: "text", text: Enum.join(&1)})

    [%{event: "start", request: ModelLanguages.put(request, :language, config.language)} | chunks] ++
      [%{event: "flush"}]
  end
end
