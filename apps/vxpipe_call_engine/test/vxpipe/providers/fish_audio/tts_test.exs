defmodule Vxpipe.Providers.FishAudio.TTSTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.TestSpeechWireServer
  alias Vxpipe.Providers.FishAudio.{Protocol, TTS, TTSRequest}

  test "streams PCM before finish on an authenticated binary websocket" do
    server = start_supervised!({TestSpeechWireServer, owner: self()})
    assert {:ok, config} = TTS.new(api_key: "synthetic-key", language: "es-MX")

    assert {:ok, descriptor, _} =
             Vxpipe.Providers.FishAudio.TTSSession.request_configuration(config)

    assert descriptor.format.sample_rate == 16_000
    refute inspect(config) =~ "synthetic-key"
    config = %{config | endpoint: TestSpeechWireServer.endpoint(server)}
    owner = self()

    task =
      Task.async(fn ->
        TTSRequest.run(config, "Una frase.", fn audio ->
          send(owner, {:pcm, audio})
          :ok
        end)
      end)

    assert_receive {:speech_wire_authorization, ["Bearer synthetic-key"]}, 1000
    assert_receive {:speech_wire_model, ["s2.1-pro"]}
    assert_receive {:speech_wire_connected, peer}

    assert %{
             "event" => "start",
             "request" => %{
               "text" => "",
               "format" => "pcm",
               "sample_rate" => 16_000,
               "language" => "es-MX",
               "reference_id" => "9a9cf47702da476aa4629e2506d4a857"
             }
           } = message(peer)

    assert %{"event" => "text", "text" => "Una frase."} = message(peer)
    assert %{"event" => "flush"} = message(peer)
    refute_receive {:speech_wire_frame, ^peer, :binary, _}, 20
    send(peer, {:send, [Protocol.frame(%{event: "audio", audio: Msgpax.Bin.new(<<1, 0>>)})]})
    assert_receive {:pcm, <<1, 0>>}, 1000
    assert %{"event" => "stop"} = message(peer)
    send(peer, {:send, [Protocol.frame(%{event: "finish", reason: "stop"})]})
    assert Task.await(task) == :ok
  end

  test "a pinned 24 kHz voice keeps the same request and playback format" do
    assert {:ok, config} = TTS.new(api_key: "fixture", sample_rate: 24_000)
    assert [%{request: %{sample_rate: 24_000}} | _] = TTS.messages(config, "Hello")

    assert {:ok, descriptor, _} =
             Vxpipe.Providers.FishAudio.TTSSession.request_configuration(config)

    assert descriptor.format.sample_rate == 24_000
  end

  test "offers only S2.1-Pro and rejects an explicit S1 selection" do
    assert [%{id: "s2.1-pro", default: true}] = TTS.models()
    assert {:error, :invalid_configuration} = TTS.new(api_key: "test", model: "s1")
  end

  test "rejects model fallback and malformed voice references" do
    assert {:error, :invalid_configuration} = TTS.new(api_key: "test", model: "unknown")
    assert {:error, :invalid_configuration} = TTS.new(api_key: "test", voice: "../private")
  end

  test "denied voice, malformed audio and failed upgrade return safe failures" do
    for response <- [:denied_voice, :string_audio, :truncated_pcm, :reject] do
      server =
        start_supervised!(
          {TestSpeechWireServer,
           owner: self(), response: if(response == :reject, do: :reject, else: :upgrade)}
        )

      {:ok, config} = TTS.new(api_key: "synthetic-key")
      config = %{config | endpoint: TestSpeechWireServer.endpoint(server)}

      task =
        Task.async(fn -> TTSRequest.run(config, "Hello", fn _ -> flunk("unexpected PCM") end) end)

      unless response == :reject do
        assert_receive {:speech_wire_connected, peer}, 1000

        frame =
          case response do
            :denied_voice -> %{event: "finish", reason: "error"}
            :string_audio -> %{event: "audio", audio: "text"}
            :truncated_pcm -> %{event: "audio", audio: Msgpax.Bin.new(<<1>>)}
          end

        send(peer, {:send, [Protocol.frame(frame)]})
      end

      assert {:error, safe} = Task.await(task)
      assert safe in [:provider_failure, :connection_unavailable]
    end
  end

  test "cancelling with outstanding credit closes the old wire and isolates the next phrase" do
    alias Vxpipe.CallEngine.Speech.{Audio, CapabilityTree, Event, Session}
    alias Vxpipe.Providers.FishAudio.TTSSession
    server = start_supervised!({TestSpeechWireServer, owner: self()})
    tree = start_supervised!({CapabilityTree, owner: self()})
    {:ok, config} = TTS.new(api_key: "synthetic-key")

    {:ok, session, :starting} =
      Session.start(CapabilityTree.scope(tree),
        provider: TTSSession,
        options: [],
        private: [config: %{config | endpoint: TestSpeechWireServer.endpoint(server)}]
      )

    assert_receive {:vxpipe_speech, %Event{kind: :ready} = ready}, 1000
    :ok = Session.ack(session, ready)
    {:ok, %{ref: first}} = Session.speak(session, "First")
    assert_receive {:speech_wire_connected, peer}, 1000
    assert_receive {:vxpipe_speech, %Event{kind: :input_submitted} = submitted}
    :ok = Session.ack(session, submitted)

    send(
      peer,
      {:send,
       [
         Protocol.frame(%{event: "audio", audio: Msgpax.Bin.new(<<1, 0>>)}),
         Protocol.frame(%{event: "audio", audio: Msgpax.Bin.new(<<2, 0>>)})
       ]}
    )

    assert_receive {:vxpipe_speech_audio, %Audio{request_ref: ^first, payload: <<1, 0>>}}, 1000
    {:ok, ticket} = Session.fence_output(session, first)
    {:ok, _} = Session.cancel(session, ticket, 0)
    assert_receive {:vxpipe_speech, %Event{kind: :cancelled} = cancelled}, 1000
    :ok = Session.ack(session, cancelled)
    assert_receive {:speech_wire_closed, ^peer}, 1000
    {:ok, %{ref: second}} = Session.speak(session, "Second")
    assert_receive {:speech_wire_connected, next}, 1000
    refute next == peer
    assert_receive {:vxpipe_speech, %Event{kind: :input_submitted} = submitted}
    :ok = Session.ack(session, submitted)

    send(
      next,
      {:send,
       [
         Protocol.frame(%{event: "audio", audio: Msgpax.Bin.new(<<3, 0>>)}),
         Protocol.frame(%{event: "finish", reason: "stop"})
       ]}
    )

    assert_receive {:vxpipe_speech_audio, %Audio{request_ref: ^second, payload: <<3, 0>>} = pcm},
                   1000

    :ok = Session.ack_audio(session, pcm)

    assert_receive {:vxpipe_speech, %Event{kind: :completed, request_ref: ^second} = completed},
                   1000

    :ok = Session.ack(session, completed)
    refute_received {:vxpipe_speech_audio, %Audio{request_ref: ^first}}
  end

  defp message(peer) do
    assert_receive {:speech_wire_frame, ^peer, :binary, bytes}, 1000
    Msgpax.unpack!(bytes)
  end
end
