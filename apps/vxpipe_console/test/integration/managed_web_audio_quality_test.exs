defmodule Vxpipe.Console.Integration.ManagedWebAudioQualityTest do
  use ExUnit.Case, async: false

  import Vxpipe.Console.TestManagedWebCall
  alias ExWebRTC.{MediaStreamTrack, PeerConnection}
  alias Vxpipe.Calls

  @moduletag :integration
  @moduletag capture_log: true

  test "a missing Opus packet survives managed WebRTC hangup in the caller's tenant" do
    options = configure()
    {:ok, tenant, key} = Calls.bootstrap_tenant("Quality loopback", [:calls], options)
    {:ok, reader} = Calls.authenticate_api_key(key.secret, options)
    {:ok, draft} = Calls.save_flow(tenant.key, source(), options)
    {:ok, published} = Calls.publish_flow(tenant.key, draft.flow_id, draft.revision, options)

    active =
      start_call(%{
        tenant: tenant.key,
        secret: key.secret,
        spec: published.flow_id,
        options: options
      })

    id = active.call.id
    caller = Map.fetch!(active.call.plan.participants, "caller").participant_id
    peer = connect(active.session_id)
    [%{sender: sender}] = PeerConnection.get_transceivers(peer)
    track = MediaStreamTrack.new(:audio)
    :ok = PeerConnection.replace_track(peer, sender.id, track)

    for sequence <- [100, 101, 102], do: send_opus(peer, track.id, sequence)

    read = fn ->
      assert {:ok, %{call_id: ^id, streams: streams}} =
               Calls.fetch_audio_quality(reader, id, options)

      Enum.filter(streams, &(&1.direction == "inbound"))
    end

    live = await_inbound(read, false, 3)
    assert %{participant_id: ^caller, expected: 3, missing: 0, partial: false} = live

    # Skip packet 103 on the wire while keeping archive delivery continuous.
    send_opus(peer, track.id, 104)
    impaired = await_inbound(read, false, 4)
    assert %{expected: 5, missing: 1, partial: false} = impaired

    monitor = Process.monitor(active.tracker)
    assert request(key.secret, :post, active.base <> "/hangup", %{}).status == 200
    assert_receive {:DOWN, ^monitor, :process, _, :normal}, 5_000
    assert {:ok, %{state: :ended}} = Calls.fetch_call(tenant.key, id, options)
    archived = await_inbound(read, true, 4)
    assert archived.stream_epoch == live.stream_epoch
    assert archived.leg_id == live.leg_id
    assert archived.sequence > impaired.sequence

    assert %{expected: 5, missing: 1, partial: false, codec: "opus", clock_rate: 48_000} =
             archived

    assert is_number(archived.jitter_ms) and is_number(archived.peak_jitter_ms)
    assert archived.peak_jitter_ms >= archived.jitter_ms

    {:ok, _, other} = Calls.bootstrap_tenant("Other tenant", [:calls], options)
    {:ok, outsider} = Calls.authenticate_api_key(other.secret, options)
    assert {:error, :call_not_found} = Calls.fetch_audio_quality(outsider, id, options)
  end

  # A valid 20 ms Opus silence frame. No external speech provider or recording.
  defp send_opus(peer, track_id, sequence) do
    packet =
      ExRTP.Packet.new(<<0xF8, 0xFF, 0xFE>>,
        sequence_number: sequence,
        timestamp: sequence * 960,
        payload_type: 111
      )

    :ok = PeerConnection.send_rtp(peer, track_id, packet)
  end

  defp await_inbound(read, final, received, attempts \\ 100) do
    case read.() do
      [%{transport: "webrtc", observation: "local", final: ^final, received: ^received} = stream] ->
        stream

      _ when attempts > 0 ->
        receive do
        after
          50 -> await_inbound(read, final, received, attempts - 1)
        end

      other ->
        flunk("Expected #{received} WebRTC packets with final=#{final}, got #{inspect(other)}")
    end
  end

  defp source do
    human = %{
      "type" => "human",
      "connection" => %{"service" => "web", "mode" => "receive", "admission" => "start_call"}
    }

    %{
      "schema_version" => Vxpipe.CallEngine.FlowDefinition.schema_version(),
      "defaults" => %{"model_type" => "llm", "capabilities" => %{}},
      "incoming_call" => %{"caller" => "caller", "handled_by" => "listener"},
      "participants" => %{"caller" => human, "listener" => human}
    }
  end
end
