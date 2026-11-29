defmodule Vxpipe.Providers.Inworld.STT do
  @moduledoc false
  @endpoint "wss://api.inworld.ai/stt/v1/transcribe:streamBidirectional"
  @enforce_keys [:api_key, :model, :encoding, :sample_rate]
  @derive {Inspect, only: [:model, :encoding, :sample_rate]}
  defstruct @enforce_keys ++ [endpoint: @endpoint, language: nil, turn_detection: :automatic]

  alias Vxpipe.CallEngine.Speech.{Model, ModelLanguages}

  def models do
    [
      Model.new("inworld/inworld-stt-1", "Inworld STT-1", true)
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
             model: "inworld/inworld-stt-1",
             encoding: :linear16,
             sample_rate: 16_000,
             language: nil,
             turn_detection: :automatic
           ),
         model <- Keyword.fetch!(options, :model),
         true <- Model.supported?(models(), model),
         code = options[:language],
         true <- is_nil(code) or ModelLanguages.valid?(:stt, "inworld", model, [code]),
         true <- options[:turn_detection] in [:automatic, :manual],
         :linear16 <- Keyword.fetch!(options, :encoding),
         16_000 <- Keyword.fetch!(options, :sample_rate) do
      {:ok, Map.new(options)}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def public_options(_options), do: {:error, :invalid_configuration}

  def connection_options(%__MODULE__{} = config) do
    %{url: config.endpoint, headers: [{"authorization", "Basic " <> config.api_key}]}
  end

  def settings(config),
    do:
      Map.take(config, [:model, :encoding, :sample_rate, :language, :turn_detection])
      |> Map.to_list()

  def setup(config) do
    fields = %{
      modelId: config.model,
      audioEncoding: "LINEAR16",
      sampleRateHertz: 16_000,
      numberOfChannels: 1
    }

    fields = ModelLanguages.put(fields, :language, config.language)

    fields =
      if config.turn_detection == :manual,
        do: Map.put(fields, :inworldSttV1Config, %{vadThreshold: 0}),
        else: fields

    JSON.encode!(%{transcribeConfig: fields})
  end

  def validate_audio(audio)
      when is_binary(audio) and byte_size(audio) in 1..32_000 and rem(byte_size(audio), 2) == 0,
      do: :ok

  def validate_audio(_audio), do: {:error, :invalid_audio}

  def decode(payload) when is_binary(payload) and byte_size(payload) <= 262_144 do
    case JSON.decode(payload) do
      {:ok, %{"error" => _}} ->
        {:error, :provider_failure}

      {:ok, %{"result" => %{"transcription" => %{"transcript" => text} = result}}}
      when is_binary(text) and byte_size(text) <= 65_536 ->
        case Map.get(result, "isFinal", false) do
          true -> {:ok, {:final, text}}
          false -> {:ok, {:partial, text}}
          _ -> {:error, :invalid_message}
        end

      {:ok, %{"result" => %{"speechStarted" => %{}}}} ->
        {:ok, :start}

      {:ok, %{"result" => %{"speechStopped" => %{}}}} ->
        {:ok, :ignore}

      {:ok, %{"result" => %{"usage" => %{"transcribedAudioMs" => duration, "modelId" => model}}}}
      when is_integer(duration) and duration >= 0 and is_binary(model) ->
        {:ok, {:usage, model}}

      {:ok, %{"result" => %{"usage" => %{}}}} ->
        {:ok, :ignore}

      _ ->
        {:error, :invalid_message}
    end
  end

  def decode(_), do: {:error, :invalid_message}
end
