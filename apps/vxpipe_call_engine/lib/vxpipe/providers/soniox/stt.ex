defmodule Vxpipe.Providers.Soniox.STT do
  @moduledoc false
  alias Vxpipe.CallEngine.Speech.{Model, ModelLanguages}
  alias Vxpipe.Providers.Soniox
  @derive {Inspect, only: [:model, :sample_rate]}
  defstruct [:api_key, :endpoint, :model, :languages, :encoding, :sample_rate]

  def models, do: [Model.new("stt-rt-v6", "Soniox STT v6", true)]

  def new(options) when is_list(options) do
    with true <- Keyword.keyword?(options),
         {:ok, public} <- public_options(Keyword.drop(options, [:api_key, :region])),
         key = Keyword.get(options, :api_key),
         region = Keyword.get(options, :region),
         :ok <- Soniox.Credential.validate("api_key", %{"api_key" => key, "region" => region}),
         {:ok, endpoints} <- Soniox.endpoints(region) do
      {:ok, struct(__MODULE__, Map.merge(public, %{api_key: key, endpoint: endpoints.stt}))}
    else
      _ -> {:error, :invalid_configuration}
    end
  end

  def new(_), do: {:error, :invalid_configuration}

  def public_options(options) when is_list(options) do
    with true <- Keyword.keyword?(options),
         {:ok, opts} <-
           Keyword.validate(options,
             model: "stt-rt-v6",
             sample_rate: 16_000,
             encoding: :linear16,
             languages: []
           ),
         true <-
           opts[:model] == "stt-rt-v6" and opts[:encoding] == :linear16 and
             opts[:sample_rate] == 16_000,
         true <- ModelLanguages.valid?(:stt, "soniox", opts[:model], opts[:languages]) do
      {:ok, Map.new(opts)}
    else
      _ -> {:error, :invalid_configuration}
    end
  end

  def public_options(_), do: {:error, :invalid_configuration}

  def settings(config),
    do: [
      model: config.model,
      encoding: config.encoding,
      sample_rate: config.sample_rate,
      languages: config.languages
    ]

  def connection_options(config),
    do: %{url: config.endpoint, headers: [{"authorization", "Bearer " <> config.api_key}]}

  def start_payload(config) do
    message = %{
      model: config.model,
      audio_format: "pcm_s16le",
      sample_rate: config.sample_rate,
      num_channels: 1,
      enable_endpoint_detection: true,
      language_hints_strict: false
    }

    JSON.encode!(
      if config.languages == [],
        do: message,
        else: Map.put(message, :language_hints, config.languages)
    )
  end

  def validate_audio(audio)
      when is_binary(audio) and byte_size(audio) in 1..32_000 and rem(byte_size(audio), 2) == 0,
      do: :ok

  def validate_audio(_audio), do: {:error, :invalid_audio}
end
