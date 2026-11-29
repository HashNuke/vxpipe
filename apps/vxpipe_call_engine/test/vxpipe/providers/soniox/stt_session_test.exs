defmodule Vxpipe.Providers.Soniox.STTSessionTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.TestSpeechWireServer
  alias Vxpipe.CallEngine.Speech.{CapabilityTree, Event, Session}
  alias Vxpipe.Providers.Soniox.{STT, STTSession}

  test "finite drain waits for endpoint and finished, ignores stale sockets and never promotes a final word" do
    server = start_supervised!({TestSpeechWireServer, owner: self()})
    tree = start_supervised!({CapabilityTree, owner: self()})
    {:ok, config} = STT.new(api_key: "example", region: "us")
    config = %{config | endpoint: TestSpeechWireServer.endpoint(server)}

    {:ok, session, :starting} =
      Session.start(CapabilityTree.scope(tree),
        provider: STTSession,
        options: [],
        private: [config: config]
      )

    assert_receive {:speech_wire_frame, peer, :text, _}, 1000
    acknowledge(session, :ready)
    provider = Session.provider(session)
    send(provider, {:vxpipe_stt_transport, self(), {:message, "invalid"}})
    send(peer, {:send, [{:text, JSON.encode!(%{tokens: [%{text: "Yes.", is_final: true}]})}]})
    acknowledge(session, :speech_started)
    acknowledge(session, :transcript)
    assert :ok = STTSession.finish_input(provider)
    assert_receive {:speech_wire_frame, ^peer, :binary, ""}
    refute_received {:vxpipe_speech, %Event{kind: :turn_ended}}

    send(
      peer,
      {:send,
       [
         {:text, JSON.encode!(%{tokens: [%{text: "<end>", is_final: true}]})},
         {:text, ~s({"finished":true})}
       ]}
    )

    acknowledge(session, :turn_ended)
    acknowledge(session, :input_finished)
    assert :ok = STTSession.finish_input(provider)
    assert :ok = Session.close(session)
  end

  test "disconnect after a committed word closes the session without ending the turn" do
    server = start_supervised!({TestSpeechWireServer, owner: self()})
    tree = start_supervised!({CapabilityTree, owner: self()})
    {:ok, config} = STT.new(api_key: "example", region: "us")
    config = %{config | endpoint: TestSpeechWireServer.endpoint(server)}

    {:ok, session, :starting} =
      Session.start(CapabilityTree.scope(tree),
        provider: STTSession,
        options: [],
        private: [config: config]
      )

    assert_receive {:speech_wire_frame, peer, :text, _}, 1000
    acknowledge(session, :ready)
    send(peer, {:send, [{:text, JSON.encode!(%{tokens: [%{text: "Yes.", is_final: true}]})}]})
    acknowledge(session, :speech_started)
    acknowledge(session, :transcript)
    send(peer, :close)
    assert_receive {:vxpipe_speech_closed, ^session, :session_failed}, 1000
    refute_received {:vxpipe_speech, %Event{kind: :turn_ended}}
  end

  defp acknowledge(session, kind) do
    assert_receive {:vxpipe_speech, %Event{kind: ^kind} = event}, 1000
    assert :ok = Session.ack(session, event)
  end

  test "upgrades with regional credentials, sends configuration before PCM and fails on delayed rejection" do
    server = start_supervised!({TestSpeechWireServer, owner: self()})
    tree = start_supervised!({CapabilityTree, owner: self()})
    assert {:ok, config} = STT.new(api_key: "example", region: "jp")
    assert STT.connection_options(config).url == "wss://stt-rt.jp.soniox.com/transcribe-websocket"
    config = %{config | endpoint: TestSpeechWireServer.endpoint(server)}

    assert {:ok, session, :starting} =
             Session.start(CapabilityTree.scope(tree),
               provider: STTSession,
               options: [],
               private: [config: config]
             )

    assert_receive {:speech_wire_authorization, ["Bearer example"]}
    assert_receive {:speech_wire_frame, peer, :text, json}, 1000

    assert JSON.decode!(json) == %{
             "model" => "stt-rt-v6",
             "sample_rate" => 16000,
             "num_channels" => 1,
             "audio_format" => "pcm_s16le",
             "enable_endpoint_detection" => true,
             "language_hints_strict" => false
           }

    assert_receive {:vxpipe_speech, %Event{kind: :ready, readiness: :initialized} = event}, 1000
    :ok = Session.ack(session, event)
    assert :ok = Session.push_audio(session, <<1, 0>>)
    assert_receive {:speech_wire_frame, ^peer, :binary, <<1, 0>>}
    send(peer, {:send, [{:text, JSON.encode!(%{error_code: 400})}]})
    assert_receive {:vxpipe_speech_closed, ^session, :session_failed}, 1000
  end
end
