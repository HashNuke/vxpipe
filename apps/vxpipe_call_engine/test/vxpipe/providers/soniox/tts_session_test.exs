defmodule Vxpipe.Providers.Soniox.TTSSessionTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.TestSpeechWireServer
  alias Vxpipe.CallEngine.Speech.{Audio, CapabilityTree, Event, Session}
  alias Vxpipe.Providers.Soniox.{TTS, TTSSession}

  setup do
    server = start_supervised!({TestSpeechWireServer, owner: self()})
    tree = start_supervised!({CapabilityTree, owner: self()})
    {:ok, config} = TTS.new(api_key: "test", region: "eu")
    config = %{config | endpoint: TestSpeechWireServer.endpoint(server)}

    {:ok, session, :starting} =
      Session.start(CapabilityTree.scope(tree),
        provider: TTSSession,
        options: [],
        private: [config: config]
      )

    assert_receive {:speech_wire_connected, peer}, 1000
    event(session, :ready)
    %{session: session, peer: peer}
  end

  test "cancel releases outstanding credit, late terminal is fenced, final audio drains before success",
       %{session: session, peer: peer} do
    {request, id} = speak(session, peer)
    deliver(peer, %{stream_id: id, audio: "AAA="})
    assert_receive {:vxpipe_speech_audio, %Audio{}}
    assert {:ok, ticket} = Session.fence_output(session, request.ref)
    assert {:ok, _} = Session.cancel(session, ticket, 0)
    assert_receive {:speech_wire_frame, ^peer, :text, cancel}
    assert JSON.decode!(cancel) == %{"stream_id" => id, "cancel" => true}
    deliver(peer, %{stream_id: id, terminated: true})
    event(session, :cancelled)
    {_, next} = speak(session, peer)
    refute next == id
    deliver(peer, %{stream_id: id, terminated: true})
    deliver(peer, %{stream_id: next, audio: "AAE=", audio_end: true})
    deliver(peer, %{stream_id: next, terminated: true})
    assert_receive {:vxpipe_speech_audio, %Audio{payload: <<0, 1>>} = audio}
    refute_received {:vxpipe_speech, %Event{kind: :completed}}
    :ok = Session.ack_audio(session, audio)
    event(session, :completed)
  end

  test "a bare termination after submitted text cannot report success", %{
    session: session,
    peer: peer
  } do
    {_, id} = speak(session, peer)
    deliver(peer, %{stream_id: id, terminated: true})
    assert_receive {:vxpipe_speech_closed, ^session, :session_failed}, 1000
    refute_received {:vxpipe_speech, %Event{kind: :completed}}
  end

  for {error, reason} <- [
        {"max_audio_duration_reached", :audio_truncated},
        {"request_timeout", :provider_timeout},
        {"max_concurrent_streams_reached", :provider_capacity}
      ] do
    test "surfaces #{error} once even when terminated follows", %{session: session, peer: peer} do
      {_, id} = speak(session, peer)
      deliver(peer, %{stream_id: id, error_code: 400, error_type: unquote(error)})
      deliver(peer, %{stream_id: id, terminated: true})
      assert_receive {:vxpipe_speech_closed, ^session, unquote(reason)}, 1000
      refute_received {:vxpipe_speech, %Event{kind: :completed}}
    end
  end

  defp speak(session, peer) do
    assert {:ok, request} = Session.speak(session, "Hello")
    assert_receive {:speech_wire_frame, ^peer, :text, start}
    assert_receive {:speech_wire_frame, ^peer, :text, text}
    assert %{"stream_id" => id, "sample_rate" => 16_000} = JSON.decode!(start)
    assert {:ok, descriptor} = Session.describe(session)
    assert descriptor.format.sample_rate == 16_000
    assert JSON.decode!(text) == %{"stream_id" => id, "text_end" => true, "text" => "Hello"}
    event(session, :input_submitted)
    {request, id}
  end

  defp deliver(peer, frame), do: send(peer, {:send, [{:text, JSON.encode!(frame)}]})

  defp event(session, kind) do
    assert_receive {:vxpipe_speech, %Event{kind: ^kind} = event}, 1000
    assert :ok = Session.ack(session, event)
  end
end
