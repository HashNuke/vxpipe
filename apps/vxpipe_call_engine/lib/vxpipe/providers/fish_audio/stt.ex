defmodule Vxpipe.Providers.FishAudio.STT do
  @moduledoc false
  @endpoint "wss://api.fish.audio/v1/asr/realtime"
  @enforce_keys [:api_key, :model, :encoding, :sample_rate]
  @derive {Inspect, only: [:model, :encoding, :sample_rate]}
  defstruct @enforce_keys ++ [endpoint: @endpoint]

  alias Vxpipe.CallEngine.Speech.Model

  def models do
    [
      Model.new(
        "transcribe-stream-1",
        "Transcribe Stream 1 (preview, automatic language detection)",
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
             model: "transcribe-stream-1",
             encoding: :linear16,
             sample_rate: 16_000
           ),
         model <- Keyword.fetch!(options, :model),
         true <- Model.supported?(models(), model),
         :linear16 <- Keyword.fetch!(options, :encoding),
         16_000 <- Keyword.fetch!(options, :sample_rate) do
      {:ok, %{model: model, encoding: :linear16, sample_rate: 16_000}}
    else
      _invalid -> {:error, :invalid_configuration}
    end
  end

  def public_options(_options), do: {:error, :invalid_configuration}

  def connection_options(%__MODULE__{} = config) do
    %{
      url: config.endpoint,
      headers: [{"authorization", "Bearer " <> config.api_key}, {"model", config.model}]
    }
  end

  def validate_audio(audio)
      when is_binary(audio) and byte_size(audio) in 1..32_000 and rem(byte_size(audio), 2) == 0,
      do: :ok

  def validate_audio(_audio), do: {:error, :invalid_audio}
end
