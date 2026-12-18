defmodule Vxpipe.Providers.Inworld.TTSSessionTest do
  use ExUnit.Case, async: true
  @moduletag :capture_log

  alias Vxpipe.CallEngine.Speech.{Audio, CapabilityTree, Event, Session}
  alias Vxpipe.CallEngine.TestTextToSpeechTransport
  alias Vxpipe.Providers.Inworld.{TTS, TTSSession}

  @voice "Ashley"

  test "reuses one transport across two utterances with per-utterance completion" do
    {session, wire} = start_session()
    assert {:ok, descriptor} = Session.describe(session)
    assert descriptor.format.sample_rate == 16_000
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

  test "cancellation ends the utterance without ending the transport" do
    {session, wire} = start_session()
    assert {:ok, %{ref: request}} = Session.speak(session, "First")
    context = assert_open(wire, "First")
    assert %Event{kind: :input_submitted} = next_event(session)

    assert {:ok, ticket} = Session.fence_output(session, request)
    assert {:ok, _playback} = Session.cancel(session, ticket, 0)
    assert_control(wire, %{"contextId" => context, "cancelContext" => %{}})

    wire_ref = TestTextToSpeechTransport.deliver_audio_with_result(wire, {context, <<1, 0>>})
    assert_receive {:test_tts_audio_result, ^wire_ref, :ok}
    refute_receive {:vxpipe_speech_audio, %Audio{request_ref: ^request}}, 20

    TestTextToSpeechTransport.deliver_control(wire, {:final, context})
    assert %Event{kind: :cancelled, request_ref: ^request} = next_event(session)

    assert {:ok, %{ref: _replacement} = _handle} = Session.speak(session, "Second")
    replacement_context = assert_open(wire, "Second")
    refute replacement_context == context
  end

  test "stale frames from a finished context cannot leak into the next utterance" do
    {session, wire} = start_session()
    assert {:ok, %{ref: first} = handle} = Session.speak(session, "Hello")
    first_context = assert_open(wire, "Hello")
    assert %Event{kind: :input_submitted, request_ref: ^first} = next_event(session)
    complete_utterance(session, wire, first, first_context, <<1, 0>>)
    assert :ok = Session.settle_output(session, handle, 1)

    assert {:ok, %{ref: second} = _handle} = Session.speak(session, "Again")
    second_context = assert_open(wire, "Again")
    assert %Event{kind: :input_submitted, request_ref: ^second} = next_event(session)

    stale_ref =
      TestTextToSpeechTransport.deliver_audio_with_result(wire, {first_context, <<9, 0>>})

    assert_receive {:test_tts_audio_result, ^stale_ref, :ok}
    refute_receive {:vxpipe_speech_audio, %Audio{payload: <<9, 0>>}}, 20

    TestTextToSpeechTransport.deliver_control(wire, {:final, first_context})
    refute_receive {:vxpipe_speech, %Event{kind: :completed}}, 20
    refute_receive {:vxpipe_speech, %Event{kind: :cancelled}}, 20

    complete_utterance(session, wire, second, second_context, <<3, 0>>)
  end

  test "connection loss fails the session closed without replay" do
    {session, wire} = start_session()
    assert {:ok, %{ref: request}} = Session.speak(session, "Hello")
    assert_open(wire, "Hello")
    assert %Event{kind: :input_submitted, request_ref: ^request} = next_event(session)

    provider = Session.provider(session)
    monitor = Process.monitor(provider)
    TestTextToSpeechTransport.disconnect(wire, :connection_lost)
    assert_receive {:DOWN, ^monitor, :process, ^provider, _reason}, 1_000
    assert_receive {:vxpipe_speech_closed, ^session, :session_failed}, 1_000
    refute_receive {:vxpipe_speech, %Event{kind: :completed, request_ref: ^request}}, 20
  end

  test "a large final audio frame drains in credited chunks before completion" do
    {session, wire} = start_session()
    assert {:ok, %{ref: request}} = Session.speak(session, "First")
    context = assert_open(wire, "First")
    assert %Event{kind: :input_submitted} = next_event(session)
    pcm = :binary.copy(<<1, 0>>, 80_000)
    reference = TestTextToSpeechTransport.deliver_audio_with_result(wire, {context, pcm})
    TestTextToSpeechTransport.deliver_control(wire, {:final, context})

    chunks =
      for _ <- 1..10 do
        assert_receive {:vxpipe_speech_audio,
                        %Audio{request_ref: ^request, payload: chunk} = audio},
                       1_000

        assert byte_size(chunk) <= 16_000
        refute_received {:test_tts_audio_result, ^reference, :ok}
        refute_received {:vxpipe_speech, %Event{kind: :completed}}
        assert :ok = Session.validate_audio(session, audio)
        assert :ok = Session.ack_audio(session, audio)
        chunk
      end

    assert IO.iodata_to_binary(chunks) == pcm
    assert_receive {:test_tts_audio_result, ^reference, :ok}, 1_000
    assert %Event{kind: :completed, request_ref: ^request} = next_event(session)
  end

  test "only context closure finishes a reply" do
    for {event, expected} <- [
          {%{"contextCreated" => %{}}, {:ok, :ignore}},
          {%{"flushCompleted" => %{}}, {:ok, :ignore}},
          {%{"audioChunk" => %{"audioContent" => "AQA="}}, {:ok, {:audio, "one", <<1, 0>>}}},
          {%{"contextClosed" => %{}}, {:ok, {:final, "one"}}},
          {%{"contextClosed" => %{}, "status" => %{"code" => 8}}, {:error, :provider_failure}}
        ] do
      frame = JSON.encode!(%{"result" => Map.put(event, "contextId", "one")})
      assert TTS.decode_frame(frame) == expected
    end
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

  defp start_session() do
    tree = start_supervised!({CapabilityTree, owner: self()})

    assert {:ok, config} = TTS.new(api_key: "Zml4dHVyZQ==", voice: @voice)

    assert {:ok, session, :starting} =
             Session.start(CapabilityTree.scope(tree),
               provider: TTSSession,
               options: [model: "inworld-tts-2", voice: @voice],
               private: [
                 config: config,
                 wire_module: TestTextToSpeechTransport,
                 wire_options: [observer: self()]
               ]
             )

    assert_receive {:test_tts_transport_started, wire, connection}, 1_000
    assert connection.headers == [{"authorization", "Basic Zml4dHVyZQ=="}]
    assert connection.url == "wss://api.inworld.ai/tts/v1/voice:streamBidirectional"
    assert %Event{kind: :ready, readiness: :initialized} = next_event(session)
    {session, wire}
  end

  defp assert_open(wire, text) do
    assert_receive {:test_tts_control, ^wire, payload}, 500

    assert %{
             "create" => %{
               "modelId" => "inworld-tts-2",
               "voiceId" => @voice,
               "audioConfig" => %{"audioEncoding" => "PCM", "sampleRateHertz" => 16_000}
             },
             "contextId" => context
           } = JSON.decode!(payload)

    assert_control(wire, %{"contextId" => context, "sendText" => %{"text" => text}})
    assert_control(wire, %{"contextId" => context, "closeContext" => %{}})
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
