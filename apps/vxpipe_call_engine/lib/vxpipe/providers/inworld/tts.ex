defmodule Vxpipe.Providers.Inworld.TTS do
  @moduledoc false
  alias Vxpipe.CallEngine.Speech.ModelLanguages

  @endpoint "wss://api.inworld.ai/tts/v1/voice:streamBidirectional"
  @rates [8_000, 16_000, 24_000, 48_000]
  @enforce_keys [:api_key, :model, :voice, :sample_rate]
  @derive {Inspect, only: [:model, :voice, :sample_rate]}
  defstruct @enforce_keys ++ [language: nil]

  alias Vxpipe.CallEngine.Speech.Model

  def models, do: [Model.new("inworld-tts-2", "Inworld TTS-2", true, Model.free_voice("Ashley"))]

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
             model: "inworld-tts-2",
             voice: "Ashley",
             language: nil,
             sample_rate: 16_000
           ),
         model <- Keyword.fetch!(options, :model),
         true <- Model.supported?(models(), model),
         voice when is_binary(voice) <- Keyword.fetch!(options, :voice),
         true <- Vxpipe.CallEngine.VoiceCatalog.Query.valid_id?(voice),
         code = Keyword.get(options, :language),
         true <- is_nil(code) or ModelLanguages.valid?(:tts, "inworld", model, [code]),
         rate <- Keyword.fetch!(options, :sample_rate),
         true <- rate in @rates do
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

  def connection_options(%__MODULE__{api_key: key}),
    do: %{url: @endpoint, headers: [{"authorization", "Basic " <> key}]}

  def new_context_id,
    do: {:ok, "ctx_" <> Base.encode16(:crypto.strong_rand_bytes(9), case: :lower)}

  def open_utterance(%__MODULE__{} = config, context, text)
      when is_binary(context) and is_binary(text) do
    create =
      ModelLanguages.put(
        %{
          modelId: config.model,
          voiceId: config.voice,
          audioConfig: %{audioEncoding: "PCM", sampleRateHertz: config.sample_rate}
        },
        :language,
        config.language
      )

    [
      JSON.encode!(%{contextId: context, create: create}),
      JSON.encode!(%{contextId: context, sendText: %{text: text}}),
      close_utterance(config, context)
    ]
  end

  def close_utterance(_config, context),
    do: JSON.encode!(%{contextId: context, closeContext: %{}})

  def cancel_utterance(_config, context),
    do: JSON.encode!(%{contextId: context, cancelContext: %{}})

  def close_socket(_config), do: nil
  def keepalive_payload(_config, _context), do: nil

  def decode_frame(payload) when is_binary(payload) and byte_size(payload) <= 1_500_000 do
    case JSON.decode(payload) do
      {:ok, %{"result" => %{"status" => %{"code" => code}}}} when code != 0 ->
        {:error, :provider_failure}

      {:ok, %{"result" => %{"contextId" => context} = event}} when is_binary(context) ->
        decode_event(event, context)

      _ ->
        {:error, :invalid_message}
    end
  end

  def decode_frame(_), do: {:error, :invalid_message}

  defp decode_event(%{"audioChunk" => %{"audioContent" => encoded}}, context)
       when is_binary(encoded) do
    with {:ok, pcm} <- Base.decode64(encoded), {:audio, pcm} <- validate_audio(pcm) do
      {:ok, {:audio, context, pcm}}
    else
      _ -> {:error, :invalid_message}
    end
  end

  defp decode_event(%{"contextClosed" => %{}}, context), do: {:ok, {:final, context}}
  defp decode_event(%{"contextCreated" => %{}}, _), do: {:ok, :ignore}
  defp decode_event(%{"flushCompleted" => %{}}, _), do: {:ok, :ignore}
  defp decode_event(_, _), do: {:error, :invalid_message}

  def validate_audio(audio) when is_binary(audio) do
    if byte_size(audio) > 0 and byte_size(audio) <= 1_048_576 and rem(byte_size(audio), 2) == 0,
      do: {:audio, audio},
      else: {:error, :invalid_message}
  end

  def validate_audio(_audio), do: {:error, :invalid_message}
end
