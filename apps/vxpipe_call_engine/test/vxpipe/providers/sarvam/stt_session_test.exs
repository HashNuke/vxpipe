defmodule Vxpipe.Providers.Sarvam.STTSessionTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.Speech.{CapabilityTree, Event, Session}
  alias Vxpipe.CallEngine.TestSpeechWireServer
  alias Vxpipe.Providers.Sarvam.{STT, STTSession}

  test "ordered PCM, revised hypotheses and final transcripts drain before clean close" do
    {session, peer} = start_session(language: "hi-IN")
    audio = :binary.copy(<<1, 0>>, 9000)
    assert :ok = Session.push_audio(session, audio)

    chunks =
      for _ <- 1..6 do
        assert %{"event" => "audio_input", "audio" => encoded} = frame(peer)
        bytes = Base.decode64!(encoded)
        assert byte_size(bytes) <= 3200
        bytes
      end

    assert IO.iodata_to_binary(chunks) == audio

    deliver(peer, %{event: "vad.speech_start"})
    assert %Event{kind: :speech_started, turn_ref: turn} = event(session)

    for text <- ["We read", "We rode"] do
      deliver(peer, %{event: "transcript.partial", text: text})
      assert %Event{kind: :transcript, turn_ref: ^turn, text: ^text} = event(session)
    end

    deliver(peer, %{event: "vad.speech_end"})
    deliver(peer, %{event: "transcript.final", text: "We rode."})
    assert %Event{kind: :turn_ended, turn_ref: ^turn, text: "We rode."} = event(session)

    assert :ok = Session.push_audio(session, <<2, 0>>)
    assert frame(peer) == %{"event" => "audio_input", "audio" => "AgA="}
    assert :ok = STTSession.finish_input(Session.provider(session))
    assert frame(peer) == %{"event" => "end"}
    deliver(peer, %{event: "transcript.final", text: "Yes."})
    assert %Event{kind: :speech_started, turn_ref: second} = event(session)
    refute second == turn
    assert %Event{kind: :turn_ended, turn_ref: ^second, text: "Yes."} = event(session)
    deliver(peer, %{event: "session.end"})
    assert %Event{kind: :input_finished} = event(session)
  end

  test "a peer closing during an unfinished utterance cannot certify complete input" do
    {session, peer} = start_session([])
    deliver(peer, %{event: "vad.speech_start"})
    assert %Event{kind: :speech_started} = event(session)
    assert :ok = STTSession.finish_input(Session.provider(session))
    assert frame(peer) == %{"event" => "end"}
    send(peer, :close)
    assert_receive {:vxpipe_speech_closed, ^session, :session_failed}, 1_000
    refute_received {:vxpipe_speech, %Event{kind: :input_finished}}
  end

  test "manual finalization keeps the stream open and is distinct from shutdown" do
    {session, peer} = start_session(turn_detection: :manual)

    assert :ok = Session.push_audio(session, <<1, 0>>)
    assert frame(peer) == %{"event" => "speech_start"}
    assert frame(peer)["event"] == "audio_input"
    assert :ok = STTSession.input_activity(Session.provider(session), :ended)
    assert frame(peer) == %{"event" => "speech_end"}
    deliver(peer, %{event: "transcript.final", text: "Manual."})
    assert %Event{kind: :speech_started} = event(session)
    assert %Event{kind: :turn_ended, text: "Manual.", endpointing: :local_gap} = event(session)
    assert :ok = STTSession.finish_input(Session.provider(session))
    assert frame(peer) == %{"event" => "end"}
    send(Session.provider(session), :drain_timeout)
    assert_receive {:vxpipe_speech_closed, ^session, :session_failed}, 1000
  end

  test "recoverable frame errors allow silent input to drain" do
    {session, peer} = start_session([])
    deliver(peer, %{event: "error", code: "chunk_too_large", is_fatal: false})
    assert :ok = Session.push_audio(session, <<0, 0>>)
    assert frame(peer)["event"] == "audio_input"
    assert :ok = STTSession.finish_input(Session.provider(session))
    assert frame(peer)["event"] == "end"
    deliver(peer, %{event: "session.end"})
    assert %Event{kind: :input_finished} = event(session)
  end

  test "fatal errors fence the session" do
    {session, peer} = start_session([])
    deliver(peer, %{event: "error", code: "invalid_config", is_fatal: true})
    assert_receive {:vxpipe_speech_closed, ^session, :session_failed}, 1000
    assert {:error, :invalid_configuration} = STT.new(api_key: "fixture", model: "saaras:v3")
  end

  test "late manual finals retain both closed input turns" do
    {session, peer} = start_session(turn_detection: :manual)

    for _ <- 1..2 do
      assert :ok = Session.push_audio(session, <<1, 0>>)
      assert frame(peer)["event"] == "speech_start"
      assert frame(peer)["event"] == "audio_input"
      assert :ok = STTSession.input_activity(Session.provider(session), :ended)
      assert frame(peer)["event"] == "speech_end"
    end

    for text <- ["First", "Second"] do
      deliver(peer, %{event: "transcript.final", text: text})
      assert %Event{kind: :speech_started} = event(session)
      assert %Event{kind: :turn_ended, text: ^text} = event(session)
    end
  end

  test "configuration close 4000 fails without replaying audio" do
    {session, peer} = start_session([])
    send(peer, {:close_with_status, 4000})
    assert_receive {:vxpipe_speech_closed, ^session, :session_failed}, 1000
    refute_received {:speech_wire_connected, _other}
  end

  defp start_session(options) do
    server = start_supervised!({TestSpeechWireServer, owner: self()})
    tree = start_supervised!({CapabilityTree, owner: self()})
    assert {:ok, config} = STT.new([api_key: "Zml4dHVyZQ=="] ++ options)

    connection = STT.connection_options(config)
    uri = URI.parse(connection.url)

    assert {uri.scheme, uri.host, uri.path} ==
             {"wss", "api.sarvam.ai", "/speech-to-text-realtime/ws"}

    assert URI.decode_query(uri.query) == %{
             "model" => "saaras:v4",
             "sample_rate" => "16000",
             "mode" => "transcribe",
             "stream_type" => "fast",
             "encoding" => "linear16",
             "language_code" => options[:language] || "auto",
             "endpointing" => if(options[:turn_detection] == :manual, do: "manual", else: "vad")
           }

    assert connection.headers == [{"api-subscription-key", "Zml4dHVyZQ=="}]

    assert {:ok, session, :starting} =
             Session.start(CapabilityTree.scope(tree),
               provider: STTSession,
               options: options,
               private: [config: %{config | endpoint: TestSpeechWireServer.endpoint(server)}]
             )

    assert_receive {:speech_wire_connected, peer}, 1000
    refute_received {:vxpipe_speech, %Event{kind: :ready}}
    deliver(peer, %{event: "session.begin"})
    assert %Event{kind: :ready, readiness: :provider_acknowledged} = event(session)
    {session, peer}
  end

  defp event(session) do
    assert_receive {:vxpipe_speech, %Event{session: ^session} = event}, 1000
    assert :ok = Session.ack(session, event)
    event
  end

  defp frame(peer) do
    assert_receive {:speech_wire_frame, ^peer, :text, payload}, 1000
    JSON.decode!(payload)
  end

  defp deliver(peer, result), do: send(peer, {:send, [{:text, JSON.encode!(result)}]})
end
