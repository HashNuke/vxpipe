defmodule Vxpipe.Providers.Soniox.TTS do
  @moduledoc false
  alias Vxpipe.CallEngine.Speech.{Model, ModelLanguages}
  alias Vxpipe.Providers.Soniox
  @derive {Inspect, only: [:model, :sample_rate]}
  defstruct [:api_key, :endpoint, :model, :voice, :language, :sample_rate]

  def models, do: [Model.new("tts-rt-v2", "Soniox TTS v2", true, Model.free_voice("Adrian"))]

  def new(options) when is_list(options) do
    with true <- Keyword.keyword?(options),
         {:ok, public} <- public_options(Keyword.drop(options, [:api_key, :region])),
         key = Keyword.get(options, :api_key),
         region = Keyword.get(options, :region),
         :ok <- Soniox.Credential.validate("api_key", %{"api_key" => key, "region" => region}),
         {:ok, endpoints} <- Soniox.endpoints(region) do
      {:ok, struct(__MODULE__, Map.merge(public, %{api_key: key, endpoint: endpoints.tts}))}
    else
      _ -> {:error, :invalid_configuration}
    end
  end

  def new(_), do: {:error, :invalid_configuration}

  def public_options(options) when is_list(options) do
    with true <- Keyword.keyword?(options),
         {:ok, opts} <-
           Keyword.validate(options,
             model: "tts-rt-v2",
             sample_rate: 24_000,
             language: "en",
             voice: "Adrian"
           ),
         true <-
           opts[:model] == "tts-rt-v2" and opts[:sample_rate] in [8_000, 16_000, 24_000, 48_000],
         true <- Vxpipe.CallEngine.VoiceCatalog.Query.valid_id?(opts[:voice]),
         true <- ModelLanguages.valid?(:tts, "soniox", opts[:model], [opts[:language]]) do
      {:ok, Map.new(opts)}
    else
      _ -> {:error, :invalid_configuration}
    end
  end

  def public_options(_), do: {:error, :invalid_configuration}

  def settings(config),
    do: [
      model: config.model,
      language: config.language,
      voice: config.voice,
      sample_rate: config.sample_rate
    ]

  def connection_options(config),
    do: %{url: config.endpoint, headers: [{"authorization", "Bearer " <> config.api_key}]}

  def validate_text(text) when is_binary(text) and byte_size(text) <= 4000 do
    if String.valid?(text) and String.trim(text) != "" and String.length(text) <= 1000,
      do: :ok,
      else: {:error, :invalid_text}
  end

  def validate_text(_), do: {:error, :invalid_text}

  def new_context_id, do: {:ok, Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)}

  def open_utterance(config, id, text) do
    [
      JSON.encode!(%{
        stream_id: id,
        model: config.model,
        language: config.language,
        voice: config.voice,
        sample_rate: config.sample_rate,
        audio_format: "pcm_s16le"
      }),
      JSON.encode!(%{stream_id: id, text: text, text_end: true})
    ]
  end

  def close_utterance(_, id), do: JSON.encode!(%{stream_id: id, cancel: true})
  def close_socket(_), do: nil
  def keepalive_payload(_, _), do: ~s({"keep_alive":true})

  def decode_frame(payload) when is_binary(payload) and byte_size(payload) <= 1_500_000 do
    case JSON.decode(payload) do
      {:ok, %{"error_code" => _, "stream_id" => id} = response} when is_binary(id) ->
        {:ok, {:stream_error, id, error_reason(response["error_type"])}}

      {:ok, %{"error_code" => _}} ->
        {:error, :provider_failure}

      {:ok, %{"stream_id" => id, "terminated" => true}} when is_binary(id) ->
        {:ok, {:terminated, id}}

      {:ok, %{"stream_id" => id, "audio" => "", "audio_end" => true}} when is_binary(id) ->
        {:ok, {:audio_end, id}}

      {:ok, %{"stream_id" => id, "audio" => encoded} = frame}
      when is_binary(id) and is_binary(encoded) ->
        with {:ok, pcm} <- Base.decode64(encoded),
             {:audio, pcm} <- validate_audio(pcm) do
          kind = if frame["audio_end"] == true, do: :last_audio, else: :audio
          {:ok, {kind, id, pcm}}
        else
          _ -> {:error, :invalid_message}
        end

      _ ->
        {:error, :invalid_message}
    end
  end

  def decode_frame(_), do: {:error, :invalid_message}

  defp error_reason("max_audio_duration_reached"), do: :audio_truncated
  defp error_reason("request_timeout"), do: :provider_timeout

  defp error_reason(type)
       when type in [
              "max_concurrent_streams_reached",
              "limit_exceeded",
              "max_concurrent_connections_reached"
            ],
       do: :provider_capacity

  defp error_reason(_), do: :session_failed

  def validate_audio(audio)
      when is_binary(audio) and byte_size(audio) in 1..1_048_576 and rem(byte_size(audio), 2) == 0,
      do: {:audio, audio}

  def validate_audio(_), do: {:error, :invalid_message}
end
