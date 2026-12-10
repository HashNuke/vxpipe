defmodule Vxpipe.Providers.AssemblyAI.TTSSessionTest do
  use ExUnit.Case, async: true
  @moduletag :capture_log

  alias Vxpipe.CallEngine.Speech.{Audio, CapabilityTree, Event, Session}
  alias Vxpipe.CallEngine.TestTextToSpeechTransport
  alias Vxpipe.Providers.AssemblyAI.{TTS, TTSSession}

  @voice "aai-kyla"

  test "reuses one transport across two utterances with per-utterance completion" do
    {session, wire} = start_session()
    assert {:ok, %{ref: first} = handle} = Session.speak(session, "Hello")
    first_context = assert_open(wire, "Hello")
    assert %Event{kind: :input_submitted, request_ref: ^first} = next_event(session)

    complete_utterance(session, wire, first, first_context, <<1, 0, 2, 0>>)
    assert :ok = Session.settle_output(session, handle, 1)

    assert {:ok, %{ref: second} = _handle} = Session.speak(session, "Again")
    second_context = assert_open(wire, "Again")
    refute second_context == first_context
    assert %Event{kind: :input_submitted, request_ref: ^second} = next_event(session)

    complete_utterance(session, wire, second, second_context, <<3, 0>>)

    refute_receive {:test_tts_transport_started, _, _}, 20
  end

  test "missing cancellation acknowledgement has a bounded failure deadline" do
    {session, wire} = start_session(cancel_timeout_ms: 100)
    assert {:ok, %{ref: request}} = Session.speak(session, "First")
    context = assert_open(wire, "First")
    assert %Event{kind: :input_submitted} = next_event(session)
    assert {:ok, ticket} = Session.fence_output(session, request)
    assert {:ok, _playback} = Session.cancel(session, ticket, 0)
    assert_receive {:test_tts_control, ^wire, {:cancel, ^context, _payload}}
    TestTextToSpeechTransport.deliver_control(wire, {:final, context})
    monitor = Process.monitor(wire)
    assert_receive {:vxpipe_speech_closed, ^session, :session_failed}, 1_000
    assert_receive {:DOWN, ^monitor, :process, ^wire, _reason}, 1_000
    refute_received {:vxpipe_speech, %Event{request_ref: ^request, kind: :cancelled}}
  end

  test "idle session sends KeepAlive, then closes safely on provider disconnect" do
    {session, wire} = start_session()
    provider = Session.provider(session)
    {_, timer} = :sys.get_state(provider).idle_timer
    send(provider, {:idle_keepalive, timer})
    assert_control(wire, %{"type" => "KeepAlive"})
    TestTextToSpeechTransport.disconnect(wire, :capacity)
    assert_receive {:vxpipe_speech_closed, ^session, :session_failed}, 1000
  end

  defp complete_utterance(session, wire, request, context, pcm) do
    wire_ref = TestTextToSpeechTransport.deliver_audio_with_result(wire, {context, pcm})

    assert_receive {:vxpipe_speech_audio,
                    %Audio{session: ^session, request_ref: ^request, payload: ^pcm} = audio}

    assert :ok = Session.validate_audio(session, audio)
    TestTextToSpeechTransport.deliver_control(wire, {:final, context})
    refute_receive {:vxpipe_speech, %Event{kind: :completed}}, 20
    assert :ok = Session.ack_audio(session, audio)
    assert_receive {:test_tts_audio_result, ^wire_ref, :ok}
    assert %Event{kind: :completed, request_ref: ^request} = next_event(session)
  end

  defp start_session(overrides \\ []) do
    tree = start_supervised!({CapabilityTree, owner: self()})

    assert {:ok, config} = TTS.new(api_key: "synthetic-assemblyai", voice: @voice)

    assert {:ok, session, :starting} =
             Session.start(CapabilityTree.scope(tree),
               provider: TTSSession,
               options: [model: "assemblyai-tts-1", voice: @voice],
               private:
                 [
                   config: config,
                   wire_module: TestTextToSpeechTransport,
                   wire_options: [observer: self()]
                 ] ++ overrides
             )

    assert_receive {:test_tts_transport_started, wire, connection}, 1_000
    assert %{"sample_rate" => "16000"} = URI.decode_query(URI.parse(connection.url).query)
    assert {:error, :busy} = TTSSession.speak(Session.provider(session), make_ref(), "Too early")
    refute_received {:vxpipe_speech, %Event{kind: :ready}}
    TestTextToSpeechTransport.deliver_control(wire, :ready)
    assert %Event{kind: :ready, readiness: :provider_acknowledged} = next_event(session)
    assert {:ok, descriptor} = Session.describe(session)
    assert descriptor.format.sample_rate == 16_000
    {session, wire}
  end

  defp assert_open(wire, text) do
    assert_receive {:test_tts_control, ^wire, {:generate, context, payload}}, 500
    assert JSON.decode!(payload) == %{"type" => "Generate", "text" => text}
    assert_control(wire, %{"type" => "Flush"})

    context
  end

  defp assert_control(wire, expected) do
    assert_receive {:test_tts_control, ^wire, payload}, 500
    assert JSON.decode!(payload) == expected
  end

  defp next_event(session) do
    assert_receive {:vxpipe_speech, %Event{session: ^session} = event}, 1_000
    assert :ok = Session.ack(session, event)
    event
  end
end
