defmodule Vxpipe.Providers.Inworld.STTSessionTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.Speech.{CapabilityTree, Event, Session}
  alias Vxpipe.CallEngine.TestSpeechWireServer
  alias Vxpipe.Providers.Inworld.{STT, STTSession}

  test "terminal usage completes input after final transcripts without waiting for a peer close" do
    {session, peer} = start_session(language: "yue")

    assert %{
             "transcribeConfig" =>
               %{
                 "modelId" => "inworld/inworld-stt-1",
                 "language" => "yue",
                 "audioEncoding" => "LINEAR16",
                 "sampleRateHertz" => 16000,
                 "numberOfChannels" => 1
               } = config
           } = frame(peer)

    refute Map.has_key?(config, "inworldSttV1Config")
    assert :ok = Session.push_audio(session, <<1, 0>>)
    assert frame(peer) == %{"audioChunk" => %{"content" => "AQA="}}

    deliver(peer, %{speechStarted: %{}})
    assert %Event{kind: :speech_started, turn_ref: turn} = event(session)

    for text <- ["We read", "We rode"] do
      deliver(peer, %{transcription: %{transcript: text, isFinal: false}})
      assert %Event{kind: :transcript, turn_ref: ^turn, text: ^text} = event(session)
    end

    deliver(peer, %{speechStopped: %{silenceDurationMs: 150}})
    deliver(peer, %{transcription: %{transcript: "We rode.", isFinal: true}})
    assert %Event{kind: :turn_ended, turn_ref: ^turn, text: "We rode."} = event(session)

    assert :ok = Session.push_audio(session, <<2, 0>>)
    assert frame(peer) == %{"audioChunk" => %{"content" => "AgA="}}
    assert :ok = STTSession.finish_input(Session.provider(session))
    assert frame(peer) == %{"closeStream" => %{}}
    deliver(peer, %{transcription: %{transcript: "Yes.", isFinal: true}})
    assert %Event{kind: :speech_started, turn_ref: second} = event(session)
    refute second == turn
    assert %Event{kind: :turn_ended, turn_ref: ^second, text: "Yes."} = event(session)
    deliver(peer, %{usage: %{transcribedAudioMs: 20, modelId: "inworld/inworld-stt-1"}})
    assert %Event{kind: :input_finished} = event(session)
  end

  test "a normal peer close completes input after the final transcript" do
    {session, peer} = start_session([])
    frame(peer)
    assert :ok = Session.push_audio(session, <<1, 0>>)
    assert frame(peer) == %{"audioChunk" => %{"content" => "AQA="}}
    assert :ok = STTSession.finish_input(Session.provider(session))
    assert frame(peer) == %{"closeStream" => %{}}
    deliver(peer, %{transcription: %{transcript: "Yes.", isFinal: true}})
    assert %Event{kind: :speech_started, turn_ref: turn} = event(session)
    assert %Event{kind: :turn_ended, turn_ref: ^turn, text: "Yes."} = event(session)
    send(peer, :close)
    assert %Event{kind: :input_finished} = event(session)
  end

  test "a peer closing during an unfinished utterance cannot certify complete input" do
    {session, peer} = start_session([])
    frame(peer)
    deliver(peer, %{speechStarted: %{}})
    assert %Event{kind: :speech_started} = event(session)
    assert :ok = STTSession.finish_input(Session.provider(session))
    assert frame(peer) == %{"closeStream" => %{}}
    send(peer, :close)
    assert_receive {:vxpipe_speech_closed, ^session, :session_failed}, 1_000
    refute_received {:vxpipe_speech, %Event{kind: :input_finished}}
  end

  test "manual finalization keeps the stream open and is distinct from shutdown" do
    {session, peer} = start_session(turn_detection: :manual)

    assert %{"transcribeConfig" => %{"inworldSttV1Config" => %{"vadThreshold" => 0}}} =
             frame(peer)

    assert :ok = Session.push_audio(session, <<1, 0>>)
    frame(peer)
    assert :ok = STTSession.input_activity(Session.provider(session), :ended)
    assert frame(peer) == %{"endTurn" => %{}}
    deliver(peer, %{transcription: %{transcript: "Manual.", isFinal: true}})
    assert %Event{kind: :speech_started} = event(session)
    assert %Event{kind: :turn_ended, text: "Manual.", endpointing: :local_gap} = event(session)
    assert :ok = STTSession.finish_input(Session.provider(session))
    assert frame(peer) == %{"closeStream" => %{}}
    send(Session.provider(session), :drain_timeout)
    assert_receive {:vxpipe_speech_closed, ^session, :session_failed}, 1000
  end

  defp start_session(options) do
    server = start_supervised!({TestSpeechWireServer, owner: self()})
    tree = start_supervised!({CapabilityTree, owner: self()})
    assert {:ok, config} = STT.new([api_key: "Zml4dHVyZQ=="] ++ options)

    assert STT.connection_options(config).url ==
             "wss://api.inworld.ai/stt/v1/transcribe:streamBidirectional"

    assert {:ok, session, :starting} =
             Session.start(CapabilityTree.scope(tree),
               provider: STTSession,
               options: options,
               private: [config: %{config | endpoint: TestSpeechWireServer.endpoint(server)}]
             )

    assert_receive {:speech_wire_connected, peer}, 1000
    assert_receive {:speech_wire_authorization, ["Basic Zml4dHVyZQ=="]}
    assert %Event{kind: :ready, readiness: :initialized} = event(session)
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

  defp deliver(peer, result), do: send(peer, {:send, [{:text, JSON.encode!(%{result: result})}]})
end
