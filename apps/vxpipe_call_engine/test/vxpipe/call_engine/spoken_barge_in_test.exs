defmodule Vxpipe.CallEngine.SpokenBargeInTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine.Command.{AttachConnection, SendText}

  alias Vxpipe.CallEngine.Event.{
    AgentSpeechProgressed,
    AgentSpeechStarted,
    AgentTurnCompleted,
    AgentTurnInterrupted,
    ParticipantTranscription,
    ParticipantTurnCompleted,
    ParticipantTurnStarted,
    TextOutput
  }

  alias Vxpipe.CallEngine.Media.{AudioFrame, AudioOutputFrame}

  alias Vxpipe.CallEngine.{
    TestCallStartup,
    TestEchoModelProvider,
    TestTransferConnection,
    TestTurnCall
  }

  alias Vxpipe.CallEngine.TestAudioOutputSink
  alias Vxpipe.CallEngine.TestGoogleSTTTransport
  alias Vxpipe.CallEngine.TestSpeechToTextTransport
  alias Vxpipe.CallEngine.TestTextToSpeechTransport

  setup do
    Vxpipe.CallEngine.RoomFormatFixture.configure_48k_room()
    original = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    settings =
      original
      |> Keyword.put(:speech_to_text, speech_to_text_settings(self()))
      |> Keyword.put(:text_to_speech, text_to_speech_settings(self()))
      |> Keyword.update!(:agent_runtime, &Keyword.put(&1, :fixture, {TestEchoModelProvider, []}))

    Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, settings)

    on_exit(fn ->
      Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, original)
    end)

    :ok
  end

  test "provider speech start interrupts active agent playout before turn commit" do
    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    {room, participant, _attachment} = create_attached_room(sink)

    assert_receive {:test_tts_transport_started, tts_transport, _connection}
    assert_receive {:test_stt_transport_started, stt_transport, _connection}

    first = text_command(room, participant, "turn-first", "give me a long answer")
    assert :ok = TestTransferConnection.send_text(first)
    assert_receive {:vxpipe_event, %ParticipantTurnStarted{sequence: 1}}
    assert_receive {:vxpipe_event, %ParticipantTurnCompleted{sequence: 2}}

    assert_receive {:vxpipe_event,
                    %TextOutput{
                      sequence: 3,
                      correlation_id: "turn-first",
                      text: first_text
                    }}

    assert_receive {:test_tts_control, ^tts_transport, first_speak}
    assert JSON.decode!(first_speak) == %{"type" => "Speak", "text" => first_text}
    assert_receive {:test_tts_control, ^tts_transport, _first_flush}

    TestTextToSpeechTransport.deliver_control(
      tts_transport,
      ~s({"type":"SpeechStarted","request_id":"req","speech_id":"dg_sp_first"})
    )

    TestTextToSpeechTransport.deliver_audio(tts_transport, :binary.copy(<<1, 0>>, 960))
    assert_receive {:test_audio_output, ^sink, _frame}
    :ok = TestAudioOutputSink.playback_started(sink)
    assert_receive {:vxpipe_event, %AgentSpeechStarted{sequence: 4}}
    :ok = TestAudioOutputSink.playback_progress(sink, 20, 100)
    assert_receive {:vxpipe_event, %AgentSpeechProgressed{sequence: 5}}

    TestSpeechToTextTransport.deliver(
      stt_transport,
      turn_message("StartOfTurn", 1, "actually make it shorter")
    )

    assert_receive {:test_audio_output_interrupt, ^sink, "turn-first", 20}
    assert_receive {:test_tts_control, ^tts_transport, interrupt_control}

    assert %{
             "type" => "Interrupt",
             "playback_offset" => %{"type" => "time_ms", "value" => 20}
           } = JSON.decode!(interrupt_control)

    assert_receive {:vxpipe_event,
                    %AgentTurnInterrupted{
                      sequence: 6,
                      correlation_id: "turn-first",
                      interrupted_by_participant_id: participant_id,
                      interrupted_by_connection_id: "conn-audio",
                      interruption_command_id: audio_command_id,
                      interruption_correlation_id: audio_turn_id,
                      played_ms: 20
                    }}

    assert participant_id == participant.participant_id

    assert_receive {:vxpipe_event,
                    %ParticipantTurnStarted{
                      sequence: 7,
                      modality: :audio,
                      command_id: ^audio_command_id,
                      correlation_id: ^audio_turn_id
                    }}

    assert_receive {:vxpipe_event,
                    %ParticipantTranscription{
                      sequence: 8,
                      text: "actually make it shorter",
                      final: false,
                      command_id: ^audio_command_id,
                      correlation_id: ^audio_turn_id
                    }}

    TestSpeechToTextTransport.deliver(
      stt_transport,
      turn_message("EndOfTurn", 2, "actually make it shorter", "model")
    )

    assert_receive {:vxpipe_event,
                    %ParticipantTranscription{
                      sequence: 9,
                      final: true,
                      command_id: ^audio_command_id,
                      correlation_id: ^audio_turn_id
                    }}

    assert_receive {:vxpipe_event,
                    %ParticipantTurnCompleted{
                      sequence: 10,
                      command_id: ^audio_command_id,
                      correlation_id: ^audio_turn_id
                    }}

    assert_receive {:vxpipe_event,
                    %TextOutput{
                      sequence: 11,
                      correlation_id: ^audio_turn_id,
                      text: replacement_text
                    }}

    refute_receive {:vxpipe_event, %AgentTurnInterrupted{}}
    refute_receive {:test_tts_control, ^tts_transport, _replacement_before_ack}

    TestTextToSpeechTransport.deliver_control(
      tts_transport,
      ~s({"type":"SpeechInterrupted","request_id":"req","audio_played_ms":20,"text_spoken":"Echo:","text_remaining":" give me a long answer","metadata":{"speech_id":"dg_sp_first"}})
    )

    assert_receive {:test_tts_control, ^tts_transport, replacement_speak}
    assert JSON.decode!(replacement_speak) == %{"type" => "Speak", "text" => replacement_text}

    TestTextToSpeechTransport.deliver_control(
      tts_transport,
      ~s({"type":"SpeechStarted","request_id":"req","speech_id":"dg_sp_replacement"})
    )

    TestTextToSpeechTransport.deliver_audio(tts_transport, <<5, 0, 6, 0>>)
    assert_receive {:test_audio_output, ^sink, %AudioOutputFrame{payload: <<5, 0, 6, 0>>}}

    TestTextToSpeechTransport.deliver_control(
      tts_transport,
      ~s({"type":"SpeechMetadata","request_id":"req","speech_id":"dg_sp_replacement"})
    )

    assert_receive {:test_audio_output_finish, ^sink, ^audio_turn_id}
    :ok = TestAudioOutputSink.playback_started(sink)
    assert_receive {:vxpipe_event, %AgentSpeechStarted{correlation_id: ^audio_turn_id}}
    :ok = TestAudioOutputSink.playback_completed(sink)
    assert_receive {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^audio_turn_id}}
  end

  test "provider speech start while the agent is idle does not emit an interruption" do
    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    {_room, _participant, _attachment} = create_attached_room(sink)

    assert_receive {:test_tts_transport_started, _tts_transport, _connection}
    assert_receive {:test_stt_transport_started, stt_transport, _connection}

    TestSpeechToTextTransport.deliver(stt_transport, turn_message("StartOfTurn", 1, "hello"))

    assert_receive {:vxpipe_event, %ParticipantTurnStarted{sequence: 1, modality: :audio}}
    assert_receive {:vxpipe_event, %ParticipantTranscription{sequence: 2, text: "hello"}}
    refute_receive {:vxpipe_event, %AgentTurnInterrupted{}}
  end

  test "Google first partial interrupts playout and its final transcript completes the same turn" do
    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    {room, participant, _attachment} = create_attached_room(sink, :google)
    assert_receive {:test_tts_transport_started, tts_transport, _connection}
    assert_receive {:test_google_stt_started, stt_transport, _connection}

    first = text_command(room, participant, "google-barge", "give me a long answer")
    assert :ok = TestTransferConnection.send_text(first)
    assert_receive {:vxpipe_event, %TextOutput{correlation_id: "google-barge"}}
    assert_receive {:test_tts_control, ^tts_transport, _speak}
    assert_receive {:test_tts_control, ^tts_transport, _flush}

    TestTextToSpeechTransport.deliver_control(
      tts_transport,
      ~s({"type":"SpeechStarted","request_id":"req","speech_id":"dg_sp_google_barge"})
    )

    TestTextToSpeechTransport.deliver_audio(tts_transport, <<1, 0, 2, 0>>)
    assert_receive {:test_audio_output, ^sink, _frame}
    assert :ok = TestAudioOutputSink.playback_started(sink)
    assert_receive {:vxpipe_event, %AgentSpeechStarted{correlation_id: "google-barge"}}

    TestGoogleSTTTransport.deliver(stt_transport, ~s({"voiceActivity":{"type":"ACTIVITY_START"}}))
    refute_receive {:test_audio_output_interrupt, ^sink, "google-barge", _played_ms}, 20

    TestGoogleSTTTransport.deliver(
      stt_transport,
      ~s({"serverContent":{"interimInputTranscription":{"text":"hello"}}})
    )

    assert_receive {:test_audio_output_interrupt, ^sink, "google-barge", _played_ms}
    assert_receive {:vxpipe_event, %AgentTurnInterrupted{correlation_id: "google-barge"}}

    assert_receive {:vxpipe_event,
                    %ParticipantTurnStarted{modality: :audio, correlation_id: turn}}

    TestGoogleSTTTransport.deliver(
      stt_transport,
      ~s({"serverContent":{"interimInputTranscription":{"text":"hello"}}})
    )

    assert_receive {:vxpipe_event,
                    %ParticipantTranscription{correlation_id: ^turn, final: false, text: "hello"}}

    TestGoogleSTTTransport.deliver(stt_transport, ~s({"voiceActivity":{"type":"ACTIVITY_END"}}))

    TestGoogleSTTTransport.deliver(
      stt_transport,
      ~s({"serverContent":{"inputTranscription":{"text":"hello there"}}})
    )

    assert_receive {:vxpipe_event,
                    %ParticipantTranscription{
                      correlation_id: ^turn,
                      final: true,
                      text: "hello there"
                    }}

    assert_receive {:vxpipe_event, %ParticipantTurnCompleted{correlation_id: ^turn}}
  end

  test "optional VAD interrupts playout before Google words and retains one caller turn" do
    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    {room, participant, attachment} = create_attached_room(sink, :google, true)
    assert_receive {:test_tts_transport_started, tts_transport, _connection}
    assert_receive {:test_google_stt_started, stt_transport, _connection}
    first = text_command(room, participant, "acoustic-barge", "give me a long answer")
    assert :ok = TestTransferConnection.send_text(first)
    assert_receive {:vxpipe_event, %TextOutput{correlation_id: "acoustic-barge"}}
    assert_receive {:test_tts_control, ^tts_transport, _speak}
    assert_receive {:test_tts_control, ^tts_transport, _flush}

    TestTextToSpeechTransport.deliver_control(
      tts_transport,
      ~s({"type":"SpeechStarted","request_id":"req","speech_id":"dg_sp_acoustic_barge"})
    )

    TestTextToSpeechTransport.deliver_audio(tts_transport, <<1, 0, 2, 0>>)
    assert_receive {:test_audio_output, ^sink, _frame}
    assert :ok = TestAudioOutputSink.playback_started(sink)
    assert_receive {:vxpipe_event, %AgentSpeechStarted{correlation_id: "acoustic-barge"}}

    <<pcm::binary-size(32_000), _rest::binary>> =
      File.read!(Vxpipe.Providers.Deepgram.LiveFixture.pcm_path())

    assert :ok =
             Vxpipe.CallEngine.push_audio(attachment, %AudioFrame{
               tenant_id: "tenant-demo",
               room_id: room.room_id,
               incarnation_id: room.incarnation_id,
               participant_id: participant.participant_id,
               connection_id: "conn-audio",
               track_id: "embedded",
               codec: :linear16,
               sample_rate: 16_000,
               channels: 1,
               sequence_number: 0,
               timestamp: 0,
               payload: pcm,
               received_at: System.monotonic_time(:millisecond)
             })

    assert_receive {:test_audio_output_interrupt, ^sink, "acoustic-barge", _played_ms}, 2_000
    assert_receive {:vxpipe_event, %AgentTurnInterrupted{correlation_id: "acoustic-barge"}}

    assert_receive {:vxpipe_event,
                    %ParticipantTurnStarted{modality: :audio, correlation_id: turn}}

    refute_received {:vxpipe_event, %ParticipantTranscription{}}
    refute_received {:vxpipe_event, %TextOutput{correlation_id: ^turn}}

    TestGoogleSTTTransport.deliver(stt_transport, ~s({"voiceActivity":{"type":"ACTIVITY_START"}}))

    TestGoogleSTTTransport.deliver(
      stt_transport,
      ~s({"serverContent":{"interimInputTranscription":{"text":"hello"}}})
    )

    assert_receive {:vxpipe_event,
                    %ParticipantTranscription{correlation_id: ^turn, final: false, text: "hello"}}

    TestGoogleSTTTransport.deliver(stt_transport, ~s({"voiceActivity":{"type":"ACTIVITY_END"}}))

    TestGoogleSTTTransport.deliver(
      stt_transport,
      ~s({"serverContent":{"inputTranscription":{"text":"hello there"}}})
    )

    # Local VAD ends the turn only after the caller's continuing stream is silent.
    assert :ok =
             Vxpipe.CallEngine.push_audio(attachment, %AudioFrame{
               tenant_id: "tenant-demo",
               room_id: room.room_id,
               incarnation_id: room.incarnation_id,
               participant_id: participant.participant_id,
               connection_id: "conn-audio",
               track_id: "embedded",
               codec: :linear16,
               sample_rate: 16_000,
               channels: 1,
               sequence_number: 1,
               timestamp: 16_000,
               payload: :binary.copy(<<0, 0>>, 16_000),
               received_at: System.monotonic_time(:millisecond)
             })

    assert_receive {:vxpipe_event,
                    %ParticipantTranscription{
                      correlation_id: ^turn,
                      final: true,
                      text: "hello there"
                    }},
                   3_000

    assert_receive {:vxpipe_event, %ParticipantTurnCompleted{correlation_id: ^turn}}
    assert_receive {:vxpipe_event, %TextOutput{correlation_id: ^turn}}
    refute_received {:vxpipe_event, %AgentTurnInterrupted{}}
    refute_received {:vxpipe_event, %ParticipantTurnStarted{modality: :audio}}
  end

  defp create_attached_room(sink, stt_provider \\ :deepgram, vad \\ false) do
    room_id = unique_id("room")

    stt =
      case stt_provider do
        :deepgram -> true
        :google -> %{provider: "google", model: "gemini-3.5-transcribe-live", vad: vad}
      end

    {_plan, room, participant} =
      TestTurnCall.start(room_id, speech_to_text: stt, text_to_speech: true)

    assert {:ok, attach} =
             AttachConnection.new(
               tenant_id: "tenant-demo",
               actor_id: "actor-demo",
               room_id: room_id,
               incarnation_id: room.incarnation_id,
               participant_id: participant.participant_id,
               connection_id: "conn-audio",
               deadline: future_deadline()
             )

    connection_options =
      if stt_provider == :google,
        do: [
          input_track: %{track_id: "embedded", codec: :linear16, sample_rate: 16_000, channels: 1}
        ],
        else: []

    assert {:ok, attachment} = TestTransferConnection.attach(attach, sink, connection_options)
    TestCallStartup.await_ready(room_id, sink)
    {room, participant, attachment}
  end

  defp text_command(room, participant, correlation_id, content) do
    assert {:ok, command} =
             SendText.new(
               tenant_id: "tenant-demo",
               actor_id: "actor-demo",
               room_id: room.room_id,
               incarnation_id: room.incarnation_id,
               participant_id: participant.participant_id,
               connection_id: "conn-audio",
               correlation_id: correlation_id,
               content: content,
               run_immediately: true,
               audio_response: true,
               deadline: future_deadline()
             )

    command
  end

  defp speech_to_text_settings(observer) do
    [
      providers: %{
        Vxpipe.Providers.Deepgram.STTSession => [
          enabled: true,
          wire_module: TestSpeechToTextTransport,
          wire_options: [observer: observer, ready_on_start: true],
          media_ingress: [
            maximum_frames: 50,
            maximum_bytes: 262_144,
            maximum_age_ms: 2_000,
            maximum_consecutive_overflows: 5
          ]
        ],
        Vxpipe.Providers.Google.STTSession => [
          enabled: true,
          wire_module: TestGoogleSTTTransport,
          wire_options: [observer: observer, ready_on_start: true],
          media_ingress: [
            maximum_frames: 50,
            maximum_bytes: 262_144,
            maximum_age_ms: 2_000,
            maximum_consecutive_overflows: 5
          ]
        ]
      }
    ]
  end

  defp text_to_speech_settings(observer) do
    [
      providers: %{
        Vxpipe.Providers.Deepgram.TTSSession => [
          enabled: true,
          wire_module: TestTextToSpeechTransport,
          wire_options: [observer: observer, ready_on_start: true],
          maximum_requests: 2
        ]
      }
    ]
  end

  defp turn_message(event, sequence, transcript, trigger \\ nil) do
    message = %{
      "type" => "TurnInfo",
      "request_id" => "request-1",
      "sequence_id" => sequence,
      "event" => event,
      "turn_index" => 0,
      "audio_window_start" => 0.0,
      "audio_window_end" => 1.0,
      "transcript" => transcript,
      "words" => [],
      "end_of_turn_confidence" => 0.8
    }

    message = if trigger == nil, do: message, else: Map.put(message, "trigger", trigger)
    JSON.encode!(message)
  end

  defp future_deadline, do: DateTime.add(DateTime.utc_now(), 5, :second)

  defp unique_id(prefix) do
    "#{prefix}-#{System.unique_integer([:positive, :monotonic])}"
  end
end
