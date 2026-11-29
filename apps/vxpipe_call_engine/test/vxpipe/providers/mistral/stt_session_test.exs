defmodule Vxpipe.Providers.Mistral.STTSessionTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.Speech.{CapabilityTree, ConversationLanguages, Event, Session}
  alias Vxpipe.CallEngine.TestSpeechWireServer, as: Wire
  alias Vxpipe.Providers.Mistral.{STT, STTSession}

  test "acknowledges settings, drains two consecutive turns and ends finite input once" do
    server = start_supervised!({Wire, owner: self()})
    tree = start_supervised!({CapabilityTree, owner: self()})
    model = "voxtral-mini-transcribe-realtime-3-0"
    assert ["fr"] == ConversationLanguages.resolve(["de", "fr-CA", "en"], :stt, "mistral", model)
    assert [] == ConversationLanguages.resolve(["de"], :stt, "mistral", model)
    {:ok, config} = STT.new(api_key: "synthetic-key", language: "fr")

    assert {:ok, session, :starting} =
             Session.start(CapabilityTree.scope(tree),
               provider: STTSession,
               options: [language: "fr"],
               private: [config: %{config | endpoint: Wire.endpoint(server)}]
             )

    assert_receive {:speech_wire_connected, wire}, 1000
    assert_receive {:speech_wire_authorization, ["Bearer synthetic-key"]}
    deliver(wire, %{type: "session.created", session: %{model: model}})
    assert_receive {:speech_wire_frame, ^wire, :text, update}, 1000

    settings = %{
      "audio_format" => %{"sample_rate" => 16_000, "encoding" => "pcm_s16le"},
      "turn_detection" => %{},
      "target_streaming_delay_ms" => 480,
      "language" => "fr"
    }

    assert JSON.decode!(update) == %{"type" => "session.update", "session" => settings}
    refute_received {:vxpipe_speech, %Event{kind: :ready}}
    deliver(wire, %{type: "session.updated", session: settings})
    assert %Event{kind: :ready} = next(session)
    assert :ok = Session.push_audio(session, <<1, 0>>)
    assert_receive {:speech_wire_frame, ^wire, :text, append}, 1000
    assert JSON.decode!(append) == %{"type" => "input_audio.append", "audio" => "AQA="}
    deliver(wire, %{type: "turn.start"})
    assert %Event{kind: :speech_started, turn_ref: first} = next(session)
    deliver(wire, %{type: "transcription.text.delta", text: ""})
    deliver(wire, %{type: "transcription.text.delta", text: "Un"})
    assert %Event{kind: :transcript, text: "Un"} = next(session)
    deliver(wire, %{type: "turn.eager_end"})
    assert %Event{kind: :eager_turn_ended} = next(session)
    deliver(wire, %{type: "turn.resume"})
    assert %Event{kind: :turn_resumed} = next(session)
    deliver(wire, %{type: "turn.end"})
    deliver(wire, %{type: "transcription.text.delta", text: " mot."})
    assert %Event{kind: :transcript, turn_ref: ^first, text: "Un mot."} = next(session)
    deliver(wire, %{type: "turn.start"})
    assert %Event{kind: :turn_ended, turn_ref: ^first, text: "Un mot."} = next(session)
    assert %Event{kind: :speech_started, turn_ref: second} = next(session)
    refute second == first
    send(Session.provider(session), {:settle_turn, first})
    deliver(wire, %{type: "turn.end"})
    deliver(wire, %{type: "transcription.text.delta", text: "Deux."})
    assert %Event{kind: :transcript, turn_ref: ^second} = next(session)
    send(Session.provider(session), {:settle_turn, second})
    assert %Event{kind: :turn_ended, text: "Deux.", turn_ref: ^second} = next(session)
    deliver(wire, %{type: "transcription.text.delta", text: "stale"})
    assert :ok = STTSession.finish_input(Session.provider(session))
    assert_receive {:speech_wire_frame, ^wire, :text, finish}
    assert JSON.decode!(finish) == %{"type" => "input_audio.end"}
    deliver(wire, %{type: "transcription.done", text: "Un mot. Deux."})
    assert %Event{kind: :input_finished} = next(session)
    refute_received {:vxpipe_speech, %Event{kind: :turn_ended}}
  end

  test "local turn control waits for the native timeout and delayed words" do
    alias Vxpipe.CallEngine.Speech.{ConversationalSTT, SileroPoolFixture}
    alias Vxpipe.CallEngine.CallSpec.CapabilitySelection
    server = start_supervised!({Wire, owner: self()})
    tree = start_supervised!({CapabilityTree, owner: self()})
    {:ok, config} = STT.new(api_key: "test-only")
    private = [config: %{config | endpoint: Wire.endpoint(server)}]

    selection =
      struct!(CapabilitySelection,
        credential_name: "default",
        options: %{},
        provider_options: %{},
        kind: :speech_to_text,
        provider: "mistral",
        model: config.model,
        vad: true
      )

    {:ok, {ConversationalSTT, public}, private} =
      Vxpipe.CallEngine.SpeechToTextRuntime.conversation(selection, {STTSession, []}, private)

    activity =
      SileroPoolFixture.options(__MODULE__,
        load: fn -> {:ok, :fixture} end,
        classify: fn _, stream, bytes ->
          {:ok, stream, List.duplicate(0.0, div(byte_size(bytes), 1024))}
        end
      )

    assert {:ok, session, :starting} =
             Session.start(CapabilityTree.scope(tree),
               provider: ConversationalSTT,
               options: public,
               private: Keyword.put(private, :activity_options, activity)
             )

    assert_receive {:speech_wire_connected, wire}, 1000
    deliver(wire, %{type: "session.created", session: %{}})
    assert_receive {:speech_wire_frame, ^wire, :text, update}, 1000
    deliver(wire, %{type: "session.updated", session: JSON.decode!(update)["session"]})
    assert %Event{kind: :ready} = next(session)
    provider = Session.provider(session)
    # Native default endpoint timeout is 3000 ms plus 480 ms transcription delay.
    assert :sys.get_state(provider).final_wait >= 3480
    deliver(wire, %{type: "turn.start"})
    deliver(wire, %{type: "transcription.text.delta", text: "One"})
    assert %Event{kind: :speech_started, turn_ref: ref} = next(session)
    assert %Event{kind: :transcript, turn_ref: ^ref} = next(session)
    deliver(wire, %{type: "turn.end"})
    deliver(wire, %{type: "transcription.text.delta", text: " more."})
    assert %Event{kind: :transcript, turn_ref: ^ref, text: "One more."} = next(session)

    assert %Event{kind: :turn_ended, turn_ref: ^ref, text: "One more.", endpointing: :local_gap} =
             next(session)
  end

  test "a preview model access error closes recognition without exposing key or vendor detail" do
    server = start_supervised!({Wire, owner: self()})
    tree = start_supervised!({CapabilityTree, owner: self()})
    {:ok, config} = STT.new(api_key: "test-only")

    assert {:ok, session, :starting} =
             Session.start(CapabilityTree.scope(tree),
               provider: STTSession,
               options: [],
               private: [config: %{config | endpoint: Wire.endpoint(server)}]
             )

    assert_receive {:speech_wire_connected, wire}, 1000
    deliver(wire, %{type: "error", error: %{code: 403, message: "private-vendor-detail"}})
    assert_receive {:vxpipe_speech_closed, ^session, reason}, 1000
    refute inspect(reason) =~ "private-vendor-detail"
    refute_received {:vxpipe_speech, %Event{kind: :ready}}
  end

  defp deliver(wire, event), do: send(wire, {:send, [text: JSON.encode!(event)]})

  defp next(session) do
    assert_receive {:vxpipe_speech, %Event{session: ^session} = event}, 1000
    assert :ok = Session.ack(session, event)
    event
  end
end
