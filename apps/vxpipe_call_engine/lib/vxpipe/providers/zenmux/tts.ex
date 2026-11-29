defmodule Vxpipe.Providers.Zenmux.TTS do
  @moduledoc false

  alias Vxpipe.CallEngine.Speech.Model
  alias Vxpipe.CallEngine.VoiceCatalog.NamedVoices
  alias Vxpipe.Providers.Zenmux.Credential

  @model "google/gemini-3.1-flash-tts-preview"
  @derive {Inspect, only: [:model, :voice, :sample_rate]}
  @enforce_keys [:api_key, :model, :voice, :sample_rate]
  defstruct @enforce_keys ++ [endpoint: "https://zenmux.ai/api/v1/audio/speech"]

  def models,
    do: [Model.new(@model, "Gemini 3.1 Flash TTS Preview", true, Model.free_voice("Kore"))]

  def new(options) when is_list(options) do
    with {key, options} <- Keyword.pop(options, :api_key),
         :ok <- Credential.validate("api_key", %{"api_key" => key}),
         {:ok, public} <- public_options(options) do
      {:ok, struct!(__MODULE__, Map.put(public, :api_key, key))}
    else
      _ -> {:error, :invalid_configuration}
    end
  end

  def new(_), do: {:error, :invalid_configuration}

  def public_options(options) when is_list(options) do
    with {:ok, options} <- Keyword.validate(options, model: @model, voice: "Kore"),
         @model <- Keyword.fetch!(options, :model),
         voice <- Keyword.fetch!(options, :voice),
         true <- NamedVoices.gemini_voice?(voice) do
      {:ok, %{model: @model, voice: voice, sample_rate: 24_000}}
    else
      _ -> {:error, :invalid_configuration}
    end
  end

  def public_options(_), do: {:error, :invalid_configuration}
  def settings(config), do: [model: config.model, voice: config.voice]

  def validate_text(text) when is_binary(text) and byte_size(text) in 1..4_000 do
    if String.valid?(text) and String.trim(text) != "" and String.length(text) <= 1_000,
      do: :ok,
      else: {:error, :invalid_text}
  end

  def validate_text(_), do: {:error, :invalid_text}

  def request_body(%__MODULE__{} = config, text),
    do: %{
      model: config.model,
      input: text,
      voice: config.voice,
      response_format: "pcm",
      stream: true
    }
end
