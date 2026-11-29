defmodule Vxpipe.Providers.Soniox.TTSTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Providers.Soniox.TTS

  test "starts a regional stream and submits a single complete utterance" do
    assert {:ok, config} =
             TTS.new(region: "in", api_key: "example", language: "fr", voice: "Adrian")

    assert TTS.connection_options(config) == %{
             url: "wss://tts-rt.in.soniox.com/tts-websocket",
             headers: [{"authorization", "Bearer example"}]
           }

    assert [start, text] = Enum.map(TTS.open_utterance(config, "id", "Bonjour."), &JSON.decode!/1)

    assert start == %{
             "model" => "tts-rt-v2",
             "language" => "fr",
             "voice" => "Adrian",
             "sample_rate" => 24000,
             "audio_format" => "pcm_s16le",
             "stream_id" => "id"
           }

    assert text == %{"stream_id" => "id", "text" => "Bonjour.", "text_end" => true}

    assert JSON.decode!(TTS.close_utterance(config, "id")) == %{
             "stream_id" => "id",
             "cancel" => true
           }

    assert JSON.decode!(TTS.keepalive_payload(config, "unused")) == %{"keep_alive" => true}
  end

  test "final audio is playable before termination and truncation is an explicit error" do
    assert {:ok, {:last_audio, "id", <<0, 1>>}} =
             TTS.decode_frame(~s({"stream_id":"id","audio":"AAE=","audio_end":true}))

    assert {:ok, {:terminated, "id"}} = TTS.decode_frame(~s({"stream_id":"id","terminated":true}))

    assert {:ok, {:stream_error, "id", :audio_truncated}} =
             TTS.decode_frame(
               ~s({"stream_id":"id","error_code":413,"error_type":"max_audio_duration_reached"})
             )

    assert {:error, :invalid_message} = TTS.decode_frame(~s({"stream_id":"id","audio":"bad"}))
  end
end
