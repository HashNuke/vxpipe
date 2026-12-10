defmodule Vxpipe.Providers.AssemblyAI.TTSSocketTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Providers.AssemblyAI.TTSSocket, as: Socket

  test "only the pinned Begin admits audio, cancellation fences the old flush and reads the next id" do
    state = Socket.initial_state(self(), 24_000)

    assert {:ok, state} =
             frame(state, %{
               type: "Begin",
               configuration: %{
                 model: "assemblyai-tts-1",
                 encoding: "pcm_s16le",
                 sample_rate: 24000
               }
             })

    assert_receive {:vxpipe_tts_transport, _, {:control, :ready}}
    state = Socket.handle_sent({:generate, "first"}, state)
    assert {:await, _, state} = audio(state, 0)
    assert_receive {:vxpipe_tts_transport, _, {:audio, _, {"first", <<1, 0>>}}}
    state = Socket.handle_sent({:cancel, "first"}, state)
    assert {:ok, state} = audio(state, 0)
    refute_received {:vxpipe_tts_transport, _, {:audio, _, _}}
    assert {:ok, state} = frame(state, %{type: "FlushDone", flush_id: 0})
    refute_received {:vxpipe_tts_transport, _, {:control, {:final, _}}}
    assert {:ok, state} = frame(state, %{type: "Cancelled"})
    assert_receive {:vxpipe_tts_transport, _, {:control, {:cancelled, "first"}}}
    state = Socket.handle_sent({:generate, "second"}, state)
    assert {:ok, state} = audio(state, 0)
    assert {:ok, state} = frame(state, %{type: "FlushDone", flush_id: 4})
    assert_receive {:vxpipe_tts_transport, _, {:control, {:final, "second"}}}
    state = Socket.handle_sent({:generate, "third"}, state)
    assert {:await, _, _} = audio(state, 5)
    assert_receive {:vxpipe_tts_transport, _, {:audio, _, {"third", <<1, 0>>}}}
  end

  test "incorrect Begin, unavailable voice and incompatible pair fail with fixed errors" do
    for message <- [
          %{type: "Begin", configuration: %{model: "wrong"}},
          %{
            type: "Begin",
            configuration: %{model: "assemblyai-tts-1", sample_rate: 16000, encoding: "pcm_s16le"}
          },
          %{type: "Error", code: 3005, error_type: "at_capacity"},
          %{type: "Error", code: 1008},
          %{type: "Error", code: 3012},
          %{type: "Error", code: 3014}
        ] do
      assert {:ok, _} = frame(Socket.initial_state(self(), 24_000), message)
      assert_receive {:vxpipe_tts_transport, _, {:control, {:error, :provider_failure}}}
    end
  end

  test "paces the twenty-first control and sends Terminate on close" do
    alias Vxpipe.CallEngine.TestSpeechWireServer
    server = start_supervised!({TestSpeechWireServer, owner: self()})

    opts = [
      owner: self(),
      connection: %{url: TestSpeechWireServer.endpoint(server), headers: [], sample_rate: 16_000},
      transport_options: []
    ]

    socket =
      start_supervised!(%{id: Socket, start: {Socket, :start_link, [opts]}, restart: :temporary})

    assert_receive {:vxpipe_socket_connected, ^socket}, 1000
    start = System.monotonic_time(:millisecond)
    for _ <- 1..21, do: assert(:ok == Socket.send_control(socket, ~s({"type":"KeepAlive"})))
    assert System.monotonic_time(:millisecond) - start >= 1000
    assert :ok = Socket.close(socket, ~s({"type":"Terminate"}))
    assert_receive {:speech_wire_frame, _, :text, ~s({"type":"Terminate"})}, 1000
  end

  test "closing a ready allocation terminates its upstream session" do
    alias Vxpipe.CallEngine.Speech.{CapabilityTree, Event, Session}
    alias Vxpipe.CallEngine.TestSpeechWireServer
    alias Vxpipe.Providers.AssemblyAI.{TTS, TTSSession}
    tree = start_supervised!({CapabilityTree, owner: self()})
    server = start_supervised!({TestSpeechWireServer, owner: self()})
    {:ok, config} = TTS.new(api_key: "fixture")

    {:ok, session, :starting} =
      Session.start(CapabilityTree.scope(tree),
        provider: TTSSession,
        options: [],
        private: [
          config: config,
          wire_module: __MODULE__,
          wire_options: [endpoint: TestSpeechWireServer.endpoint(server)]
        ]
      )

    assert_receive {:speech_wire_connected, peer}, 1000

    send(
      peer,
      {:send,
       [
         {:text,
          ~s({"type":"Begin","configuration":{"model":"assemblyai-tts-1","sample_rate":16000,"encoding":"pcm_s16le"}})}
       ]}
    )

    assert_receive {:vxpipe_speech, %Event{kind: :ready} = ready}, 1000
    :ok = Session.ack(session, ready)
    assert :ok = Session.close(session)
    assert_receive {:speech_wire_frame, ^peer, :text, ~s({"type":"Terminate"})}, 1000
  end

  def start_link(options) do
    endpoint = options |> Keyword.fetch!(:transport_options) |> Keyword.fetch!(:endpoint)
    connection = %{Keyword.fetch!(options, :connection) | url: endpoint}
    Socket.start_link(Keyword.merge(options, connection: connection, transport_options: []))
  end

  defp audio(state, id),
    do: frame(state, %{type: "Audio", flush_id: id, audio: Base.encode64(<<1, 0>>)})

  defp frame(state, message), do: Socket.handle_frame({:text, JSON.encode!(message)}, state)
end
