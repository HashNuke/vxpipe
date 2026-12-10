defmodule Vxpipe.Providers.Zenmux.TTSTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.{ModelCatalog, VoiceCatalog}
  alias Vxpipe.Providers.Zenmux.{TTS, TTSSession, TTSStream}

  @model "google/gemini-3.1-flash-tts-preview"
  @scope %{provider: "zenmux", model: @model, capability: "text_to_speech"}
  test "offers only scoped Gemini presets and no explicit language hint" do
    assert {:ok, [%{id: @model, languages: %{default: "input_text", values: []}}]} =
             ModelCatalog.models("zenmux", "text_to_speech")

    assert {:ok, %{search: true}} = VoiceCatalog.describe(@scope)
    assert {:ok, %{id: "Puck"}} = VoiceCatalog.get(@scope, "Puck", %{})
    assert {:ok, nil} = VoiceCatalog.get(@scope, "puck", %{})
    assert {:ok, descriptor} = TTSSession.configure([])
    assert descriptor.format.sample_rate == 24_000
    assert descriptor.settings.voice == "Kore"
    assert {:ok, config} = TTS.new(api_key: "fixture", voice: "Puck")

    assert TTS.request_body(config, "Hola") == %{
             model: @model,
             input: "Hola",
             voice: "Puck",
             response_format: "pcm",
             stream: true
           }

    for opts <- [
          [voice: "puck"],
          [model: "other"],
          [language: "es"],
          [endpoint: "https://example.org"]
        ] do
      assert {:error, :invalid_configuration} = TTSSession.configure(opts)
    end
  end

  test "reads fragmented SSE through ordered terminals and joins split PCM samples" do
    input = ": heartbeat\r\r" <> audio("a") <> audio("bcd") <> done()
    assert {:ok, state, ["abcd"]} = feed_bytes(input)
    assert :ok = TTSStream.finish(state)
  end

  test "rejects incomplete streams, provider failures and invalid audio" do
    for input <- [
          audio("ab"),
          done(),
          audio("a") <> done(),
          audio("ab") <> "data:[DONE]\n\n",
          audio("ab") <> done() <> audio("ab"),
          audio("ab", "audio/l16;rate=8000"),
          "event:error\ndata:{}\n\n",
          "data:{\"error\":{}}\n\n"
        ] do
      result = with {:ok, state, _} <- feed_bytes(input), do: TTSStream.finish(state)
      assert {:error, _} = result
    end
  end

  test "streams only HTTP 200 event streams and stops at consumer refusal" do
    alias Vxpipe.CallEngine.TestTTSHTTPServer, as: Server
    alias Vxpipe.Providers.Zenmux.TTSRequest

    assert {:ok, config} = TTS.new(api_key: "offline-test", voice: "Puck")
    chunks = [audio("ab"), audio("cd"), done()]

    for {status, mime, consume?, expected} <- [
          {200, "text/event-stream; charset=utf-8", true, :ok},
          {200, "text/event-stream", false, {:error, :provider_unavailable}},
          {200, "text/plain", true, {:error, :provider_unavailable}},
          {401, "text/event-stream", true, {:error, :provider_unavailable}},
          {302, "text/event-stream", true, {:error, :provider_unavailable}}
        ] do
      server =
        start_supervised!({Server, owner: self(), chunks: chunks, type: mime, status: status})

      result =
        TTSRequest.run(%{config | endpoint: Server.endpoint(server)}, "Hola", fn pcm ->
          send(self(), {:pcm, pcm})
          if consume?, do: :ok, else: {:error, :credit_timeout}
        end)

      assert result == expected

      assert_received {:tts_http_request, _, "/tts/bytes", ["Bearer offline-test"],
                       %{"input" => "Hola", "voice" => "Puck", "model" => @model}}

      if status == 200 and String.starts_with?(mime, "text/event-stream") do
        assert_received {:pcm, "ab"}
        if consume?, do: assert_received({:pcm, "cd"})
      end

      refute_received {:pcm, _}
      refute_received {:tts_http_request, _, _, _, _}
    end
  end

  test "bounds pending frames, decoded PCM, phrase length, and rejects corrupt base64 or terminal order" do
    for input <- [
          "data:" <> String.duplicate("x", 1_400_000),
          audio(:binary.copy(<<0>>, 131_073)),
          audio("ab") <> done() <> done(),
          "data:{\"type\":\"speech.audio.delta\",\"mime_type\":\"audio/L16;rate=24000\",\"audio\":\"!\"}\n\n"
        ] do
      assert {:error, _} = TTSStream.feed(TTSStream.new(), input)
    end

    assert {:error, :invalid_text} = TTS.validate_text(String.duplicate("a", 1001))
    assert {:error, :invalid_text} = TTS.validate_text(<<255>>)
  end

  defp feed_bytes(input) do
    for <<byte <- input>>, reduce: {:ok, TTSStream.new(), []} do
      {:ok, state, audio} ->
        with {:ok, next, chunks} <- TTSStream.feed(state, <<byte>>),
             do: {:ok, next, audio ++ chunks}

      error ->
        error
    end
  end

  defp audio(bytes, mime \\ "Audio/L16;rate=24000"),
    do:
      "data:" <>
        JSON.encode!(%{type: "speech.audio.delta", audio: Base.encode64(bytes), mime_type: mime}) <>
        "\r\n\r\n"

  defp done, do: "data: {\"type\":\ndata:\"speech.audio.done\"}\n\ndata:[DONE]\n\n"
end
