defmodule Vxpipe.Console.Integration.DataRequestNativeTest do
  use ExUnit.Case, async: false
  import Vxpipe.Console.TestManagedWebCall
  import Vxpipe.Console.TestDataRequestFlow
  alias ExRTP.Packet
  alias ExWebRTC.{MediaStreamTrack, PeerConnection}
  alias Membrane.Opus.Encoder.Native, as: OpusEncoder
  alias Vxpipe.{CallEngine, Calls}
  alias Vxpipe.CallEngine.Provider.MorseCode.{Config, Encoder}
  alias Vxpipe.CallEngine.Capability.SpeechToSpeech
  alias Vxpipe.Persistence.{DataRequestStore, Repo}
  alias Vxpipe.Providers.MorseCode.{STSSession, DuplexSTSSession}

  @moduletag :integration
  @moduletag capture_log: true
  @input "TOOL data_request {}"

  setup do
    c = configure_flow()
    settings = Application.fetch_env!(:vxpipe_call_engine, CallEngine.Application)

    Application.put_env(
      :vxpipe_call_engine,
      CallEngine.Application,
      Keyword.put(settings, :speech_to_speech,
        providers: %{STSSession => [enabled: true], DuplexSTSSession => [enabled: true]}
      )
    )

    c
  end

  for {model, success, result} <- [
        {"morse", true, "DATA READY"},
        {"morse-duplex", false, "REJECTED"}
      ] do
    test "published #{model} calls settle a private response and resume once over WebRTC", c do
      active = published_call(c, unquote(model))
      {peer, channel} = ready(active)
      intake = Map.fetch!(active.call.plan.participants, "intake")

      capability =
        CallEngine.ParticipantCapabilitySupervisor.whereis_speech_to_speech(
          c.tenant,
          active.call.room_id,
          intake.participant_id
        )

      assert is_pid(capability)
      greet(peer, channel)
      assert :ok = SpeechToSpeech.push_text(capability, @input)
      assert_receive {:delivery, worker, "/crm", headers, raw}, 5_000
      body = JSON.decode!(raw)
      id = body["request_id"]
      # Export only the microphone turn. The synthetic tool cue has no caller onset.
      assert body["caller"]["messages"] == ["HI"]
      assert body["agent"]["participant_id"] == intake.participant_id
      assert body["call_id"] == active.call.id
      assert header(headers, "webhook-id") == id
      assert {:ok, %{target: target, receipt: nil}} = DataRequestStore.fetch(Repo, c.pin, id)
      assert target.participant_key == "intake"
      assert target.participant_id == intake.participant_id
      assert target.activation_id == intake.activation_id
      assert target.incarnation_id == active.call.incarnation_id

      fields = put_in(values(), ["crm_info", "acquired"], unquote(success))
      deliver(c, worker, id, fields, unquote(success))
      assert %{status: 202, body: pending} = callback(c, id, c.issued, fields)
      assert pending["success"] == unquote(success)
      assert pending["global_revision"] == 1
      assert pending["queued_at"] == nil

      assert_speech(peer, channel, ["CHECKING", unquote(result)], id)
      assert %{status: 200, body: queued} = callback(c, id, c.issued, fields)
      assert is_binary(queued["queued_at"])
      assert Map.put(queued, "queued_at", nil) == pending
      assert %{status: 200, body: ^queued} = callback(c, id, c.issued, fields)

      # Keep observing the ordered channel through the next normal reply.
      # A replay must not start another announcement or result turn.
      assert :ok = SpeechToSpeech.push_text(capability, "OK")
      assert_speech(peer, channel, ["RECEIVED OK"], id)
      refute_received {:test_agent_runtime_stream, _, _}
      finish(c, active)
      assert callback(c, id, c.issued, fields).status == 410
      {:ok, principal} = Calls.authenticate_api_key(c.secret, c.options)
      ended = details(c, active, principal, 1)

      assert [entry] =
               for(%{"value" => %{"variable_update" => update}} <- ended["timeline"], do: update)

      assert entry["request_id"] == id
      assert entry["event_id"] == queued["event_id"]
      assert entry["success"] == unquote(success)
      assert entry["global_revision"] == 1
    end
  end

  defp greet(peer, channel) do
    [%{sender: sender}] = PeerConnection.get_transceivers(peer)
    track = MediaStreamTrack.new(:audio)
    :ok = PeerConnection.replace_track(peer, sender.id, track)
    {:ok, config} = Config.new(sample_rate: 48_000, unit_duration_ms: 40)
    {:ok, pcm} = Encoder.encode(config, "HI")
    encoder = OpusEncoder.create(48_000, 1, 2_048, 64_000, 3_001)
    # Pad the codec delay and pace each 20 ms packet as a microphone would.
    chunks = for <<chunk::binary-size(1_920) <- pcm <> :binary.copy(<<0>>, 5_760)>>, do: chunk

    start = System.monotonic_time(:millisecond)

    for {frame, sequence} <- Enum.with_index(chunks) do
      {:ok, payload} = OpusEncoder.encode_packet(encoder, frame, 960)

      packet =
        Packet.new(payload,
          payload_type: 111,
          sequence_number: sequence,
          timestamp: sequence * 960,
          ssrc: 123
        )

      receive do
      after
        max(start + sequence * 20 - System.monotonic_time(:millisecond), 0) -> :ok
      end

      :ok = PeerConnection.send_rtp(peer, track.id, packet)
    end

    assert_speech(peer, channel, ["RECEIVED HI"], nil)
  end

  defp published_call(c, model) do
    # Tolerate Opus delay and energy loss at the edges of a Morse tone.
    native = %{
      "provider" => "morse",
      "model" => model,
      "options" => %{
        "unit_duration_ms" => 40,
        "window_duration_ms" => 20,
        "detection_threshold" => 2_400,
        "frequency_tolerance_hz" => 250
      }
    }

    flow =
      source()
      |> Map.put("tool_visibility", "full")
      |> Map.put("defaults", %{"model_type" => "speech_to_speech", "capabilities" => %{}})
      |> put_in(["participants", "intake", "capabilities"], %{"speech_to_speech" => native})

    {:ok, draft} = Calls.save_flow(c.tenant, flow, Keyword.put(c.options, :flow_id, c.spec))
    assert draft.validation_errors == []
    {:ok, _} = Calls.publish_flow(c.tenant, c.spec, draft.revision, c.options)
    start_call(c)
  end

  defp deliver(c, worker, _id, _fields, true) do
    send(worker, {:deliver, receiver(c, c.issued)})
    assert_receive {:ack, 204}, 3_000
  end

  defp deliver(c, worker, id, fields, false) do
    send(worker, :acknowledge)
    assert %{status: 202} = callback(c, id, c.issued, fields)
  end

  defp assert_speech(peer, channel, expected, request_id) do
    deadline = System.monotonic_time(:millisecond) + 15_000
    consume_speech(peer, channel, expected, request_id, deadline)
  end

  defp consume_speech(peer, channel, expected, id, deadline) do
    receive do
      {:ex_webrtc, ^peer, {:data, ^channel, raw}} ->
        refute raw =~ "call_variables_updated"
        refute raw =~ ~s("C42")
        refute raw =~ "marketing_opt_in"
        if id, do: refute(raw =~ id)

        case JSON.decode!(raw) do
          %{"type" => "bot-output", "data" => %{"text" => text, "spoken_status" => "completed"}} ->
            assert [^text | remaining] = expected
            consume_speech(peer, channel, remaining, id, deadline)

          %{"type" => "bot-stopped-speaking"} when expected == [] ->
            :ok

          %{"type" => "error"} ->
            flunk("unexpected WebRTC error")

          _ ->
            consume_speech(peer, channel, expected, id, deadline)
        end
    after
      max(0, deadline - System.monotonic_time(:millisecond)) ->
        flunk("native WebRTC speech did not finish, remaining #{inspect(expected)}")
    end
  end
end
