defmodule Vxpipe.Providers.FishAudio.STTSessionTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.Speech.{CapabilityTree, Event, Session}
  alias Vxpipe.CallEngine.TestSpeechWireServer
  alias Vxpipe.Providers.FishAudio.{Protocol, STT, STTSession}

  test "native VAD replaces drafts, commits empty turns once and drains after final recognition" do
    {session, peer} = start_session()

    assert %{
             "type" => "config",
             "audio" => %{"format" => "pcm_s16le", "channels" => 1, "sample_rate" => 16000},
             "turn_detection" => %{"mode" => "vad"},
             "results" => %{"drafts" => true, "diarize" => false, "tag_audio_events" => false}
           } = message(peer)

    deliver(peer, %{type: "session_started", request_id: "fixture"})
    assert %Event{kind: :ready} = event(session)
    assert :ok = Session.push_audio(session, <<1, 0>>)
    assert %{"type" => "audio", "data" => %Msgpax.Bin{data: <<1, 0>>}} = message(peer)
    deliver(peer, %{type: "speech_start", turn_index: 0})
    assert %Event{kind: :speech_started, turn_ref: first} = event(session)

    for draft <- ["Tuesday", "Thursday"] do
      deliver(peer, %{type: "draft", turn_index: 0, text: draft})
      assert %Event{kind: :transcript, text: ^draft, turn_ref: ^first} = event(session)
    end

    deliver(peer, %{type: "error", error_type: "engine_error", recoverable: true})
    deliver(peer, %{type: "committed", turn_index: 0, text: "Thursday", degraded: true})
    assert %Event{kind: :turn_ended, text: "Thursday", turn_ref: ^first} = event(session)
    deliver(peer, %{type: "committed", turn_index: 0, text: "Thursday"})
    deliver(peer, %{type: "speech_start", turn_index: 1})
    assert %Event{kind: :speech_started, turn_ref: second} = event(session)
    assert first != second
    assert :ok = STTSession.finish_input(Session.provider(session))
    assert %{"type" => "audio_done"} = message(peer)
    deliver(peer, %{type: "committed", turn_index: 1, text: ""})
    assert %Event{kind: :turn_ended, text: "", turn_ref: ^second} = event(session)
    deliver(peer, %{type: "session_done"})
    send(peer, :close)
    assert %Event{kind: :input_finished} = event(session)
  end

  test "an explicitly empty commit cannot promote the previous draft into a caller reply" do
    alias Vxpipe.CallEngine.Speech.{STTTurnStart, LocalTurnEnd}
    {session, peer} = start_session()
    deliver(peer, %{type: "session_started", request_id: "fixture"})
    event(session)
    deliver(peer, %{type: "speech_start", turn_index: 0})
    event(session)
    deliver(peer, %{type: "draft", turn_index: 0, text: "discard me"})
    draft = event(session)
    deliver(peer, %{type: "committed", turn_index: 0, text: ""})
    commit = event(session)
    assert {:ok, turns, _} = STTTurnStart.native(STTTurnStart.new(), draft)
    assert {:ok, _, [turn_ended: fields]} = STTTurnStart.native(turns, commit)
    assert Keyword.fetch!(fields, :text) == ""
    local = LocalTurnEnd.new(finalize?: true)
    assert {:ok, local, _, _} = LocalTurnEnd.native(local, draft)
    assert {:ok, local, _, _} = LocalTurnEnd.acoustic_ended(local)
    assert {:ok, local, _, _} = LocalTurnEnd.hangover_elapsed(local)
    assert {:ok, _, emissions, _} = LocalTurnEnd.native(local, commit)
    assert emissions |> Keyword.fetch!(:turn_ended) |> Keyword.fetch!(:text) == ""
  end

  test "a startup timeout closes the socket without readiness" do
    {session, _} = start_session()
    send(Session.provider(session), :setup_timeout)
    assert_receive {:vxpipe_speech_closed, ^session, _}, 1000
    refute_received {:vxpipe_speech, %Event{kind: :ready}}
  end

  test "a session_done before audio_done cannot certify a subsequent drain" do
    {session, peer} = start_session()
    deliver(peer, %{type: "session_started", request_id: "fixture"})
    event(session)
    deliver(peer, %{type: "session_done"})
    assert_receive {:vxpipe_speech_closed, ^session, :session_failed}, 1000
  end

  test "silent input can drain, while a missing terminal times out" do
    {session, peer} = start_session()
    deliver(peer, %{type: "session_started", request_id: "fixture"})
    event(session)
    assert :ok = STTSession.finish_input(Session.provider(session))
    assert %{"type" => "config"} = message(peer)
    assert %{"type" => "audio_done"} = message(peer)
    send(Session.provider(session), :drain_timeout)
    assert_receive {:vxpipe_speech_closed, ^session, :session_failed}, 1000
    refute_received {:vxpipe_speech, %Event{kind: :input_finished}}
  end

  test "a silent session keeps its socket active, bounds input and drains without a turn" do
    {session, peer} = start_session()
    provider = Session.provider(session)
    assert %{"type" => "config"} = message(peer)
    deliver(peer, %{type: "session_started", request_id: "fixture"})
    event(session)
    send(:sys.get_state(provider).wire, :keepalive)
    assert_receive {:speech_wire_frame, ^peer, :ping, _}, 1000
    assert :ok = STTSession.input_activity(provider, :ended)
    assert %{"type" => "finalize"} = message(peer)
    assert {:error, :invalid_audio} = STT.validate_audio(:binary.copy(<<0>>, 32_002))
    assert :ok = STTSession.finish_input(provider)
    assert %{"type" => "audio_done"} = message(peer)
    deliver(peer, %{type: "session_done"})
    send(peer, :close)
    assert %Event{kind: :input_finished} = event(session)
    refute_received {:vxpipe_speech, %Event{kind: :turn_ended}}
  end

  test "a replacement session ignores messages from a previous socket" do
    {session, old_peer} = start_session()
    old_socket = :sys.get_state(Session.provider(session)).wire
    deliver(old_peer, %{type: "session_started", request_id: "old"})
    event(session)
    assert :ok = Session.close(session)
    assert_receive {:speech_wire_closed, ^old_peer}, 1000

    {replacement, peer} = start_session()
    deliver(peer, %{type: "session_started", request_id: "new"})
    assert %Event{kind: :ready, provider_request_id: "new"} = event(replacement)

    send(
      Session.provider(replacement),
      {:vxpipe_stt_transport, old_socket,
       {:message, %{"type" => "speech_start", "turn_index" => 0}}}
    )

    deliver(peer, %{type: "speech_start", turn_index: 0})
    assert %Event{kind: :speech_started, provider_request_id: "new"} = event(replacement)
    deliver(peer, %{type: "committed", turn_index: 0, text: "Next"})
    assert %Event{kind: :turn_ended, text: "Next"} = event(replacement)
  end

  defp start_session do
    server = start_supervised!({TestSpeechWireServer, owner: self()})

    tree =
      start_supervised!(Supervisor.child_spec({CapabilityTree, owner: self()}, id: make_ref()))

    assert {:ok, config} = STT.new(api_key: "synthetic-key")

    assert {:ok, session, :starting} =
             Session.start(CapabilityTree.scope(tree),
               provider: STTSession,
               options: [],
               private: [config: %{config | endpoint: TestSpeechWireServer.endpoint(server)}]
             )

    assert_receive {:speech_wire_authorization, ["Bearer synthetic-key"]}, 1000
    assert_receive {:speech_wire_model, ["transcribe-stream-1"]}
    assert_receive {:speech_wire_connected, peer}, 1000
    {session, peer}
  end

  defp message(peer) do
    assert_receive {:speech_wire_frame, ^peer, :binary, bytes}, 1000
    Msgpax.unpack!(bytes, binary: true)
  end

  defp deliver(peer, message), do: send(peer, {:send, [Protocol.frame(message)]})

  defp event(session) do
    assert_receive {:vxpipe_speech, %Event{session: ^session} = event}, 1000
    assert :ok = Session.ack(session, event)
    event
  end
end
