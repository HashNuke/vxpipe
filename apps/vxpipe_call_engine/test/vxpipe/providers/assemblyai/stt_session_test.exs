defmodule Vxpipe.Providers.AssemblyAI.STTSessionTest do
  use ExUnit.Case, async: true
  @moduletag :capture_log
  alias Vxpipe.CallEngine.Speech.{CapabilityTree, Event, Session}
  alias Vxpipe.CallEngine.TestCartesiaSTTTransport, as: Wire
  alias Vxpipe.Providers.AssemblyAI.{STT, STTSession}

  test "Begin gates framed audio and Termination confirms final words and padded tail" do
    {session, wire} = start_session([])
    pid = Session.provider(session)
    assert :ok = STTSession.push_audio(pid, <<7, 0>>)
    refute_received {:cartesia_stt_audio, _, _}
    begin_session(session, wire)
    audio = :binary.copy(<<1, 0>>, 800)
    assert :ok = Session.push_audio(session, audio)
    assert_receive {:cartesia_stt_audio, ^wire, <<7, 0, frame::binary-size(1598)>>}
    assert frame == binary_part(audio, 0, 1598)
    deliver(wire, %{type: "SpeechStarted"})
    assert %Event{kind: :speech_started, turn_ref: first} = event(session)
    turn(wire, 0, false, "My knee")
    assert %Event{kind: :transcript, text: "My knee", turn_ref: ^first} = event(session)
    turn(wire, 0, false, "My name")
    assert %Event{kind: :transcript, text: "My name", turn_ref: ^first} = event(session)
    turn(wire, 0, true, "My name.")
    assert %Event{kind: :turn_ended, turn_ref: ^first} = event(session)
    turn(wire, 0, true, "My name.")
    deliver(wire, %{type: "SpeechStarted"})
    assert %Event{kind: :speech_started, turn_ref: second} = event(session)
    refute second == first
    assert :ok = STTSession.finish_input(pid)
    assert_receive {:cartesia_stt_audio, ^wire, <<1, 0, 0::size(5104)>>}
    assert_receive {:cartesia_stt_finish_input, ^wire}
    turn(wire, 1, true, "Second.")
    assert %Event{kind: :turn_ended, turn_ref: ^second} = event(session)
    deliver(wire, %{type: "Termination"})
    assert %Event{kind: :input_finished} = event(session)
  end

  test "manual endpoint flushes accepted audio first, tolerating an early final" do
    {session, wire} = start_session(mode: :manual)
    begin_session(session, wire)
    assert :ok = Session.push_audio(session, <<7, 0>>)
    deliver(wire, %{type: "SpeechStarted"})
    assert %Event{kind: :speech_started} = event(session)
    turn(wire, 0, true, "Early.")
    assert %Event{kind: :turn_ended} = event(session)
    assert :ok = Session.input_activity(session, :ended)
    assert_receive {:cartesia_stt_audio, ^wire, <<7, 0, 0::size(5104)>>}
    assert_receive {:assemblyai_force_endpoint, ^wire}
    turn(wire, 1, true, "")
    deliver(wire, %{type: "SpeechStarted"})
    assert %Event{kind: :speech_started} = event(session)
  end

  test "local VAD retains ownership across a native early final" do
    alias Vxpipe.CallEngine.Speech.{ConversationalSTT, SileroPoolFixture}
    tree = start_supervised!({CapabilityTree, owner: self()})
    {:ok, config} = STT.new(api_key: "fixture", mode: :manual)

    classify = fn _, stream, <<sample::little-16, _::binary>> = audio ->
      {:ok, stream,
       List.duplicate(if(sample > 0, do: 0.9, else: 0.0), div(byte_size(audio), 1024))}
    end

    activity =
      SileroPoolFixture.options(__MODULE__, load: fn -> {:ok, :model} end, classify: classify)

    options = STT.settings(config)

    assert {:ok, session, :starting} =
             Session.start(CapabilityTree.scope(tree),
               provider: ConversationalSTT,
               options: [provider: STTSession, options: options, vad: true],
               private: [
                 recognizer: STTSession,
                 recognizer_options: options,
                 recognizer_private: [
                   config: config,
                   wire_module: Wire,
                   wire_options: [observer: self()]
                 ],
                 activity_options: activity,
                 endpoint_hangover_ms: 20,
                 final_wait_ms: 100
               ]
             )

    assert_receive {:cartesia_stt_started, wire, _}, 1000
    deliver(wire, %{type: "Begin", id: "local-room"})
    assert %Event{kind: :ready} = event(session)
    assert :ok = Session.push_audio(session, :binary.copy(<<1, 0>>, 2048))
    assert %Event{kind: :speech_started, turn_ref: ref} = event(session)
    deliver(wire, %{type: "SpeechStarted"})
    turn(wire, 0, true, "Early.")
    assert %Event{kind: :transcript, turn_ref: ^ref, text: "Early."} = event(session)
    refute_received {:vxpipe_speech, %Event{kind: :turn_ended}}
    assert :ok = Session.push_audio(session, :binary.copy(<<0, 0>>, 8192))

    assert %Event{kind: :turn_ended, turn_ref: ^ref, text: "Early.", endpointing: :local_gap} =
             event(session)
  end

  test "pre-ready capacity rejects new PCM without replaying or losing accepted frames" do
    {session, wire} = start_session([])
    pid = Session.provider(session)
    block = :binary.copy(<<1, 0>>, 16_000)
    assert :ok = STTSession.push_audio(pid, block)
    assert :ok = STTSession.push_audio(pid, block)
    assert {:error, :busy} = STTSession.push_audio(pid, <<9, 0>>)
    begin_session(session, wire)

    frames =
      for _ <- 1..40 do
        assert_receive {:cartesia_stt_audio, ^wire, frame}
        assert byte_size(frame) == 1600
        frame
      end

    assert IO.iodata_to_binary(frames) == block <> block
    assert :ok = STTSession.finish_input(pid)
    assert_receive {:cartesia_stt_finish_input, ^wire}
    send(pid, :drain_timeout)
    assert_receive {:vxpipe_speech_closed, ^session, :session_failed}
    refute_received {:vxpipe_speech, %Event{kind: :input_finished}}
  end

  for code <- [3005, 3009] do
    test "upstream refusal #{code} never acknowledges startup" do
      {session, wire} = start_session([])
      deliver(wire, %{type: "Error", error: "sensitive", code: unquote(code)})
      assert_receive {:vxpipe_speech_closed, ^session, reason}, 1000
      assert reason in [:initialization_failed, :session_failed]
    end
  end

  defp start_session(options) do
    tree = start_supervised!({CapabilityTree, owner: self()})
    {:ok, config} = STT.new([api_key: "synthetic-key"] ++ options)

    assert {:ok, session, :starting} =
             Session.start(CapabilityTree.scope(tree),
               provider: STTSession,
               options: options,
               private: [config: config, wire_module: Wire, wire_options: [observer: self()]]
             )

    assert_receive {:cartesia_stt_started, wire, _connection}, 1000
    {session, wire}
  end

  defp begin_session(session, wire) do
    deliver(wire, %{type: "Begin", id: "fake-session"})
    assert %Event{kind: :ready, readiness: :provider_acknowledged} = event(session)
  end

  defp turn(wire, order, final, text),
    do:
      deliver(wire, %{
        type: "Turn",
        turn_order: order,
        transcript: text,
        end_of_turn: final,
        turn_is_formatted: true
      })

  defp deliver(wire, message), do: Wire.deliver(wire, message)

  defp event(session) do
    assert_receive {:vxpipe_speech, %Event{session: ^session} = event}, 1000
    assert :ok = Session.ack(session, event)
    event
  end
end
