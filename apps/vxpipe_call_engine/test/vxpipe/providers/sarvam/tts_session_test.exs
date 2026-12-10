defmodule Vxpipe.Providers.Sarvam.TTSSessionTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.Speech.{Audio, CapabilityTree, Event, Session}
  alias Vxpipe.CallEngine.TestSpeechWireServer
  alias Vxpipe.Providers.Sarvam.{TTS, TTSSession, Voices}

  test "an explicit 24 kHz selection preserves the wire rate and session format" do
    assert {:ok, config} = TTS.new(api_key: "fixture", sample_rate: 24_000)
    assert [%{data: %{speech_sample_rate: "24000"}} | _] = TTS.frames(config, "Hello")
    assert {:ok, descriptor, _} = TTSSession.request_configuration(config)
    assert descriptor.format.sample_rate == 24_000
  end

  test "catalog personas retain their exact ID and use case independently of locale" do
    assert {:ok, page} =
             Voices.list(
               %{model: "bulbul:v4-flash"},
               %{search: "", cursor: nil, filters: %{}},
               %{},
               []
             )

    assert page.total > 200
    assert length(page.voices) == 50

    assert {:ok, %{id: "simran_en_customer", description: "customer"}} =
             Voices.get(%{model: "bulbul:v4-flash"}, "simran_en_customer", %{}, [])

    assert {:error, :invalid_configuration} =
             TTS.new(api_key: "fixture", voice: "Simran_en_customer")
  end

  test "short phrases flush, credited audio precedes final, interruption opens a fresh socket" do
    server = start_supervised!({TestSpeechWireServer, owner: self()})
    tree = start_supervised!({CapabilityTree, owner: self()})
    opts = [language: "or-IN", voice: "simran_en_customer"]
    assert {:ok, config} = TTS.new([api_key: "fixture"] ++ opts)

    assert %{url: url, headers: [{"api-subscription-key", "fixture"}]} =
             TTS.connection_options(config)

    assert %{scheme: "wss", host: "api.sarvam.ai", path: "/text-to-speech/ws", query: query} =
             URI.parse(url)

    assert URI.decode_query(query) == %{
             "model" => "bulbul:v4-flash",
             "send_completion_event" => "true"
           }

    assert {:ok, session, :starting} =
             Session.start(CapabilityTree.scope(tree),
               provider: TTSSession,
               options: opts,
               private: [config: %{config | endpoint: TestSpeechWireServer.endpoint(server)}]
             )

    event(session, :ready)
    assert {:ok, %{ref: first}} = Session.speak(session, "One")
    first_peer = utterance("One")
    event(session, :input_submitted)
    audio(first_peer)
    assert_receive {:vxpipe_speech_audio, %Audio{request_ref: ^first}}
    monitor = Process.monitor(first_peer)
    assert {:ok, ticket} = Session.fence_output(session, first)
    assert {:ok, _} = Session.cancel(session, ticket, 0)
    event(session, :cancelled)
    assert_receive {:DOWN, ^monitor, :process, ^first_peer, _}, 1000

    assert {:ok, %{ref: second}} = Session.speak(session, "Two")
    peer = utterance("Two")
    refute peer == first_peer
    event(session, :input_submitted)
    audio(peer)
    assert_receive {:vxpipe_speech_audio, %Audio{request_ref: ^second, payload: <<1, 0>>} = pcm}
    send(peer, {:send, [{:text, JSON.encode!(%{type: "event", data: %{event_type: "final"}})}]})
    refute_receive {:vxpipe_speech, %Event{kind: :completed}}, 20
    assert :ok = Session.ack_audio(session, pcm)
    event(session, :completed)
  end

  test "long multilingual text travels once in ordered, bounded text messages and a final flush" do
    {:ok, config} = TTS.new(api_key: "fixture")
    text = String.duplicate("अ", 2501)
    assert :ok = TTS.validate_text(text)

    assert [
             %{type: "config"},
             %{type: "text", data: %{text: first}},
             %{type: "text", data: %{text: second}},
             %{type: "flush"}
           ] = TTS.frames(config, text)

    assert String.length(first) == 2500
    assert first <> second == text
  end

  test "a denied synthesis socket leaves an independent recognizer usable" do
    alias Vxpipe.Providers.Sarvam.{STT, STTSession, TTSRequest}
    reject = start_supervised!({TestSpeechWireServer, owner: self(), response: :reject})
    accept = start_supervised!({TestSpeechWireServer, owner: self()})
    tree = start_supervised!({CapabilityTree, owner: self()})
    assert {:ok, tts} = TTS.new(api_key: "fixture")
    assert {:ok, stt} = STT.new(api_key: "fixture")

    assert {:ok, session, :starting} =
             Session.start(CapabilityTree.scope(tree),
               provider: STTSession,
               options: [],
               private: [config: %{stt | endpoint: TestSpeechWireServer.endpoint(accept)}]
             )

    assert_receive {:speech_wire_connected, peer}
    send(peer, {:send, [{:text, ~s({"event":"session.begin"})}]})
    event(session, :ready)

    assert {:error, _} =
             TTSRequest.run(
               %{tts | endpoint: TestSpeechWireServer.endpoint(reject)},
               "Hello",
               fn _ -> flunk("unexpected audio") end
             )

    assert :ok = Session.push_audio(session, <<0, 0>>)
    assert frame(peer)["event"] == "audio_input"
  end

  defp event(session, kind) do
    assert_receive {:vxpipe_speech, %Event{session: ^session, kind: ^kind} = event}, 1000
    assert :ok = Session.ack(session, event)
  end

  defp utterance(text) do
    assert_receive {:speech_wire_connected, peer}, 1000

    assert %{
             "type" => "config",
             "data" => %{
               "language_code" => "od-IN",
               "speaker" => "simran_en_customer",
               "output_audio_codec" => "linear16",
               "speech_sample_rate" => "16000"
             }
           } = frame(peer)

    assert frame(peer) == %{"type" => "text", "data" => %{"text" => text}}
    assert frame(peer) == %{"type" => "flush"}
    peer
  end

  defp frame(peer) do
    assert_receive {:speech_wire_frame, ^peer, :text, payload}, 1000
    JSON.decode!(payload)
  end

  defp audio(peer),
    do:
      send(
        peer,
        {:send,
         [
           {:text,
            JSON.encode!(%{type: "audio", data: %{audio: "AQA=", content_type: "audio/pcm"}})}
         ]}
      )
end
