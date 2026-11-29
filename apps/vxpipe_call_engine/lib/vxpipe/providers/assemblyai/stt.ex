defmodule Vxpipe.Providers.AssemblyAI.STT do
  @moduledoc false
  alias Vxpipe.CallEngine.Speech.{Model, ModelLanguages}
  alias Vxpipe.Providers.AssemblyAI.Connection

  @model "assemblyai-stt-3-7-realtime-agent"
  @endpoint "wss://streaming.us.assemblyai.com/v3/ws"
  @defaults [
    model: @model,
    sample_rate: 16_000,
    encoding: :linear16,
    language_codes: [],
    mode: :automatic
  ]
  @derive {Inspect, only: [:model, :sample_rate, :mode]}
  defstruct [:api_key] ++ @defaults

  def settings(config), do: config |> Map.from_struct() |> Map.delete(:api_key) |> Map.to_list()

  def models, do: [Model.new(@model, "AssemblyAI Realtime Agent", true)]
  def new(options), do: Connection.new(__MODULE__, options)

  def public_options(options) do
    with true <- Keyword.keyword?(options),
         {:ok, settings} <- Keyword.validate(options, @defaults),
         %{model: @model, sample_rate: 16_000, encoding: :linear16, mode: mode} = public <-
           Map.new(settings),
         true <- mode in [:automatic, :manual],
         true <- ModelLanguages.valid?(:stt, "assemblyai", @model, public.language_codes) do
      {:ok, public}
    else
      _ -> {:error, :invalid_configuration}
    end
  end

  def connection_options(config) do
    query = %{speech_model: config.model, sample_rate: config.sample_rate, encoding: "pcm_s16le"}
    query = if config.mode == :manual, do: Map.put(query, :mode, "manual"), else: query
    hints = if config.language_codes != [], do: JSON.encode!(config.language_codes)

    Connection.websocket(
      @endpoint,
      ModelLanguages.put(query, :language_codes, hints),
      config.api_key
    )
  end
end
