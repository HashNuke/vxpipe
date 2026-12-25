defmodule Vxpipe.Gateway.AudioQuality.PlayoutTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.Media.{AudioOutputFrame, OutputSink}
  alias Vxpipe.Gateway.Media.AudioOutput
  alias Vxpipe.Gateway.WebRTC.AudioEgress

  for transport <- [:sip, :websocket, :webrtc] do
    test "#{transport} accounts for three missed deadlines as one 60 ms direct playout underrun" do
      transport = unquote(transport)
      {sink, clock, leg, module} = start_sink(transport)
      :atomics.put(clock, 1, 2000)
      push(sink, leg, transport)
      advance(sink, clock, 2020)
      :atomics.put(clock, 1, 2080)
      push(sink, leg, transport)
      assert :ok = OutputSink.finish(sink, "turn", self())
      advance(sink, clock, 2100)

      # Pausing between completed turns and clearing an empty active turn
      # abandon pending waits. Neither interval can become a confirmed gap.
      :atomics.put(clock, 1, 3000)
      push(sink, leg, transport)
      advance(sink, clock, 3020)
      :atomics.put(clock, 1, 3100)
      assert {:ok, 20} = OutputSink.clear(sink)
      :atomics.put(clock, 1, 4000)
      push(sink, leg, transport)
      advance(sink, clock, 4020)
      :atomics.put(clock, 1, 4300)
      stop_supervised!({module, leg})

      assert_receive {:sample,
                      %{
                        final: true,
                        leg_id: ^leg,
                        transport: ^transport,
                        direction: :outbound,
                        observation: :local,
                        buffer: "direct_playout",
                        underruns: 1,
                        missing_audio_ms: 60,
                        expected: nil,
                        jitter_ms: nil,
                        missing: nil,
                        partial: false
                      }},
                     1000
    end
  end

  test "a short final frame that only becomes playable on finish recovers the gap" do
    {sink, clock, leg, module} = start_sink(:webrtc)
    push(sink, leg, :webrtc)
    advance(sink, clock, 20)
    :atomics.put(clock, 1, 80)
    push(sink, leg, :webrtc, :participant, 480)
    assert :ok = OutputSink.finish(sink, "turn", self())
    advance(sink, clock, 100)
    stop_supervised!({module, leg})
    assert_receive {:sample, %{final: true, underruns: 1, missing_audio_ms: 60}}
  end

  test "a room-only WebSocket cannot claim zero direct underruns" do
    {sink, clock, leg, module} = start_sink(:websocket)
    push(sink, leg, :websocket, :room)
    assert :ok = OutputSink.finish(sink, "turn", self())
    advance(sink, clock, 20)
    stop_supervised!({module, leg})
    assert_receive {:sample, %{final: true, underruns: nil, missing_audio_ms: nil}}
  end

  test "renegotiation splits the WebRTC epoch and discards an unfinished wait" do
    {sink, clock, leg, module} = start_sink(:webrtc)
    push(sink, leg, :webrtc)
    advance(sink, clock, 20)
    send(sink, :vxpipe_audio_quality_renegotiated)
    :atomics.put(clock, 1, 180)
    push(sink, leg, :webrtc)
    stop_supervised!({module, leg})
    assert_receive {:sample, %{final: true, stream_epoch: first, underruns: 0}}
    assert_receive {:sample, %{final: true, stream_epoch: next, underruns: 0}}
    refute first == next
  end

  defp start_sink(transport) do
    parent = self()
    clock = :atomics.new(1, [])
    leg = "leg_#{System.unique_integer([:positive])}"
    codec = if transport == :webrtc, do: :opus, else: :pcmu

    quality_options = [
      open: fn _room ->
        # A round trip from the observer to the sink orders the monitor signal
        # before teardown. Otherwise a fast shutdown can yield :noproc.
        {:monitors, [process: sink]} = Process.info(self(), :monitors)
        _ = :sys.get_state(sink)
        send(parent, {:observing, sink})
        {:ok, parent}
      end,
      publish: fn pid, sample ->
        send(pid, {:sample, sample})
        :ok
      end
    ]

    options = [
      room_format: %{sample_rate: 48_000, frame_samples: 960, channels: 1},
      tenant_id: "tenant",
      room_id: "room",
      incarnation_id: "incarnation",
      participant_id: "caller",
      connection_id: leg,
      owner: self(),
      quality_profile: {transport, codec},
      quality_options: quality_options,
      clock: fn -> :atomics.get(clock, 1) end,
      schedule: fn target, message, _ -> send(parent, {:pace, target, message}) end
    ]

    {sink, module} =
      if transport == :webrtc do
        opts =
          options ++
            [
              encoder: {Vxpipe.Gateway.TestOpusEncoder, [observer: self()]},
              peer_connection: self(),
              track_id: "track",
              send_rtp: fn _, _, _ -> :ok end
            ]

        {start_observed_sink(AudioEgress, opts), AudioEgress}
      else
        opts =
          options ++
            [
              pipeline: Vxpipe.Gateway.TestAudioOutputPipeline,
              pipeline_supervisor: Vxpipe.Gateway.TestAudioOutputPipelineSupervisor,
              pipeline_options: [test_observer: self()]
            ]

        sink = start_observed_sink(AudioOutput, opts)
        assert :ok = AudioOutput.start_pipeline(sink)
        assert_receive {:test_audio_output_pipeline_started, id, _, ^sink}
        send(sink, {:vxpipe_audio_output_pipeline_ready, id})
        {sink, AudioOutput}
      end

    {sink, clock, leg, module}
  end

  defp start_observed_sink(module, opts) do
    sink = start_supervised!({module, opts})
    assert_receive {:observing, ^sink}
    sink
  end

  defp advance(sink, clock, now) do
    assert_receive {:pace, ^sink, message}
    :atomics.put(clock, 1, now)
    send(sink, message)
    _ = :sys.get_state(sink)
  end

  defp push(sink, leg, transport, origin \\ :participant, samples \\ 960) do
    frame = %AudioOutputFrame{
      tenant_id: "tenant",
      room_id: "room",
      incarnation_id: "incarnation",
      participant_id: "agent",
      connection_id: leg,
      command_id: "command",
      correlation_id: "turn",
      codec: :linear16,
      sample_rate: 48_000,
      channels: 1,
      byte_order: :little,
      payload: :binary.copy(<<0, 0>>, samples),
      reply_to: self(),
      origin: origin,
      audio_scope: if(origin == :room, do: :mixed, else: :conversation)
    }

    assert :ok = OutputSink.push(sink, frame)

    if transport != :webrtc do
      assert_receive {:test_audio_output_pipeline_push, id, %{timestamp: timestamp}}
      send(sink, {:vxpipe_audio_output_pipeline_sent, id, timestamp})
    end
  end
end
