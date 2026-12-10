defmodule Vxpipe.Providers.AssemblyAI.TTS do
  @moduledoc false
  alias Vxpipe.CallEngine.Speech.{Model, ModelLanguages}
  alias Vxpipe.Providers.AssemblyAI.Connection

  @model "assemblyai-tts-1"
  @languages Map.new(
               Enum.zip(
                 ~w(en es de it pt fr),
                 ~w(english spanish german italian portuguese french)
               )
             )
  @defaults [model: @model, voice: "aai-kyla", sample_rate: 16_000, language: nil]
  @derive {Inspect, only: [:model, :sample_rate]}
  defstruct [:api_key, :endpoint] ++ @defaults

  def settings(config),
    do: config |> Map.from_struct() |> Map.drop([:api_key, :endpoint]) |> Map.to_list()

  def models, do: [Model.new(@model, "AssemblyAI TTS 1", true, Model.free_voice("aai-kyla"))]
  def new(options), do: Connection.new(__MODULE__, :tts, options)

  def public_options(options) do
    with true <- Keyword.keyword?(options),
         {:ok, settings} <- Keyword.validate(options, @defaults),
         %{model: @model, sample_rate: rate, voice: voice, language: code} = public <-
           Map.new(settings),
         true <- rate in [16_000, 24_000],
         true <- valid_voice?(voice),
         true <- is_nil(code) or Map.has_key?(@languages, code) do
      {:ok, public}
    else
      _ -> {:error, :invalid_configuration}
    end
  end

  defdelegate valid_voice?(id), to: Vxpipe.CallEngine.VoiceCatalog.Query, as: :valid_id?

  def connection_options(config) do
    query = %{
      model_id: config.model,
      voice_id: config.voice,
      sample_rate: config.sample_rate,
      encoding: "pcm_s16le"
    }

    Connection.websocket(
      config.endpoint,
      ModelLanguages.put(query, :language, @languages[config.language]),
      config.api_key
    )
    |> Map.put(:sample_rate, config.sample_rate)
  end

  def validate_text(text) when is_binary(text) and byte_size(text) in 1..8000 do
    if String.valid?(text) and String.trim(text) != "" and
         length(String.to_charlist(text)) <= 2000, do: :ok, else: {:error, :invalid_text}
  end

  def validate_text(_), do: {:error, :invalid_text}
end
