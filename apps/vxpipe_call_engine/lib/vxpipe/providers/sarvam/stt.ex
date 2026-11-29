defmodule Vxpipe.Providers.Sarvam.STT do
  @moduledoc false
  @endpoint "wss://api.sarvam.ai/speech-to-text-realtime/ws"
  @enforce_keys [:api_key, :model, :encoding, :sample_rate]
  @derive {Inspect, only: [:model, :encoding, :sample_rate]}
  defstruct @enforce_keys ++ [endpoint: @endpoint, language: nil, turn_detection: :automatic]

  alias Vxpipe.CallEngine.Speech.{Model, ModelLanguages}

  def models do
    [
      Model.new("saaras:v4", "Saaras v4", true)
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
             model: "saaras:v4",
             encoding: :linear16,
             sample_rate: 16_000,
             language: nil,
             turn_detection: :automatic
           ),
         model <- Keyword.fetch!(options, :model),
         true <- Model.supported?(models(), model),
         code = options[:language],
         true <- is_nil(code) or ModelLanguages.valid?(:stt, "sarvam", model, [code]),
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
    query =
      URI.encode_query(%{
        model: config.model,
        language_code: config.language || "auto",
        mode: "transcribe",
        stream_type: "fast",
        encoding: "linear16",
        sample_rate: config.sample_rate,
        endpointing: if(config.turn_detection == :manual, do: "manual", else: "vad")
      })

    %{url: config.endpoint <> "?" <> query, headers: [{"api-subscription-key", config.api_key}]}
  end

  def settings(config),
    do:
      Map.take(config, [:model, :encoding, :sample_rate, :language, :turn_detection])
      |> Map.to_list()

  def validate_audio(audio)
      when is_binary(audio) and byte_size(audio) in 1..32_000 and rem(byte_size(audio), 2) == 0,
      do: :ok

  def validate_audio(_audio), do: {:error, :invalid_audio}

  def decode(payload) when is_binary(payload) and byte_size(payload) <= 262_144 do
    case JSON.decode(payload) do
      {:ok, %{"event" => "error", "is_fatal" => true}} ->
        {:error, :provider_failure}

      {:ok, %{"event" => "error", "is_fatal" => false}} ->
        {:ok, :ignore}

      {:ok, %{"event" => "session.begin"}} ->
        {:ok, :ready}

      {:ok, %{"event" => "session.end"}} ->
        {:ok, :ended}

      {:ok, %{"event" => "vad.speech_start"}} ->
        {:ok, :start}

      {:ok, %{"event" => name}} when name in ["vad.speech_end", "pong", "config.updated"] ->
        {:ok, :ignore}

      {:ok, %{"event" => name, "text" => text}}
      when name in ["transcript.partial", "transcript.final"] and is_binary(text) and
             byte_size(text) <= 65_536 ->
        {:ok, {if(name == "transcript.partial", do: :partial, else: :final), text}}

      _ ->
        {:error, :invalid_message}
    end
  end

  def decode(_), do: {:error, :invalid_message}
end
