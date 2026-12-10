defmodule Vxpipe.Providers.AssemblyAI.WireTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Providers.AssemblyAI.{STT, TTS}

  test "STT pins US residency, raw key and one JSON hint array" do
    assert {:ok, config} =
             STT.new(api_key: "synthetic-key", language_codes: ~w(zh yue), mode: :manual)

    %{url: url, headers: headers} = STT.connection_options(config)
    assert headers == [{"authorization", "synthetic-key"}]
    uri = URI.parse(url)
    assert {uri.scheme, uri.host, uri.path} == {"wss", "streaming.us.assemblyai.com", "/v3/ws"}

    assert URI.decode_query(uri.query) == %{
             "encoding" => "pcm_s16le",
             "sample_rate" => "16000",
             "language_codes" => ~s(["zh","yue"]),
             "mode" => "manual",
             "speech_model" => "assemblyai-stt-3-7-realtime-agent"
           }

    assert {:ok, unsteered} = STT.new(api_key: "synthetic-key")
    refute STT.connection_options(unsteered).url =~ "language_codes"
    refute inspect(config) =~ "synthetic-key"
    assert {:error, :invalid_configuration} = STT.public_options(api_key: "private")
  end

  test "TTS keeps model, selected voice, language and credential separate" do
    assert {:ok, config} =
             TTS.new(
               api_key: "synthetic-key",
               voice: "library-voice",
               language: "pt",
               sample_rate: 24_000
             )

    %{url: url, headers: headers} = TTS.connection_options(config)
    assert headers == [{"authorization", "synthetic-key"}]
    uri = URI.parse(url)
    assert {uri.scheme, uri.host, uri.path} == {"wss", "tts.us.assemblyai.com", "/v1/ws"}

    assert URI.decode_query(uri.query) == %{
             "voice_id" => "library-voice",
             "language" => "portuguese",
             "model_id" => "assemblyai-tts-1",
             "encoding" => "pcm_s16le",
             "sample_rate" => "24000"
           }

    assert {:ok, default} = TTS.new(api_key: "synthetic-key")
    refute TTS.connection_options(default).url =~ "language="
    assert TTS.connection_options(default).url =~ "voice_id=aai-kyla"
    refute inspect(config) =~ "synthetic-key"
    assert {:error, :invalid_configuration} = TTS.public_options(voice: "invalid id")
  end

  test "Generate text limit counts Unicode code points" do
    pair = "e\u0301"
    assert :ok = TTS.validate_text(String.duplicate(pair, 1000))
    assert {:error, :invalid_text} = TTS.validate_text(String.duplicate(pair, 1001))
    assert {:error, :invalid_text} = TTS.validate_text(<<255>>)
  end
end
