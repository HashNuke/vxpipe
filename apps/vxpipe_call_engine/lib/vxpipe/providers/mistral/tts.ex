defmodule Vxpipe.Providers.Mistral.TTS do
  @moduledoc false
  alias Vxpipe.CallEngine.Speech.Model
  @model "voxtral-mini-tts-3-0"
  @enforce_keys [:api_key, :model, :voice, :sample_rate]
  @derive {Inspect, only: [:model, :voice, :sample_rate]}
  defstruct @enforce_keys ++ [endpoint: "wss://api.mistral.ai/v1/audio/speech/realtime"]

  def models,
    do: [Model.new(@model, "Voxtral Mini TTS 3 (preview)", true, Model.free_voice("voice_447"))]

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
    with true <- Keyword.keyword?(options),
         {:ok, public} <-
           Keyword.validate(options, model: @model, voice: "voice_447", sample_rate: 24_000),
         @model <- public[:model],
         24_000 <- public[:sample_rate],
         voice when is_binary(voice) <- public[:voice],
         true <- Regex.match?(~r/\Avoice_[0-9]{1,8}\z/, voice) do
      {:ok, Map.new(public)}
    else
      _ -> {:error, :invalid_configuration}
    end
  end

  def public_options(_), do: {:error, :invalid_configuration}

  def settings(config),
    do: [model: config.model, voice: config.voice, sample_rate: config.sample_rate]

  def connection_options(config),
    do: %{
      url: config.endpoint <> "?" <> URI.encode_query(model: config.model),
      headers: [{"authorization", "Bearer " <> config.api_key}],
      voice: config.voice
    }

  def new_context_id, do: {:ok, Base.encode16(:crypto.strong_rand_bytes(12))}

  def open_utterance(_config, context, text),
    do: [
      {:append, context, JSON.encode!(%{type: "input_text.append", text: text})},
      ~s({"type":"input_text.flush"})
    ]

  def close_utterance(_config, _context), do: ~s({"type":"input_text.flush"})
  def close_socket(_config), do: ~s({"type":"input_text.end"})
  def keepalive_payload(_config, _context), do: nil

  def validate_audio(audio)
      when is_binary(audio) and byte_size(audio) in 2..1_048_576 and rem(byte_size(audio), 2) == 0,
      do: {:audio, audio}

  def validate_audio(_), do: {:error, :invalid_audio}

  def validate_text(text) when is_binary(text) do
    if String.valid?(text) and String.trim(text) != "" and byte_size(text) <= 4_000 and
         String.length(text) <= 1_000, do: :ok, else: {:error, :invalid_text}
  end

  def validate_text(_text), do: {:error, :invalid_text}
end
