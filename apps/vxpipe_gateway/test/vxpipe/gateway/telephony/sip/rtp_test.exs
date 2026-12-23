defmodule Vxpipe.Gateway.Telephony.SIP.RTPTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Gateway.Telephony.SIP.RTP
  alias ExRTP.Packet

  @peer %{ip: {127, 0, 0, 1}, port: 18000, dtmf: 110}
  @source {{127, 0, 0, 1}, 18000}
  @audio :binary.copy(<<0x7F>>, 160)

  test "a second agreed payload follows the received PT, not the transmit codec" do
    rtp = RTP.new(Map.merge(@peer, %{codec: :g722, receive_pts: [9, 0]}))

    assert {:audio, %{codec: :pcmu, sample_rate: 8000}, _} =
             RTP.receive_packet(rtp, @source, frame(1, 0))
  end

  test "G722 uses PT 9 and advances 160 ticks for 320 samples" do
    state = RTP.new(Map.put(@peer, :codec, :g722))
    assert {:drop, ^state} = RTP.receive_packet(state, @source, frame(1, 0))
    {a, next} = RTP.encode(state, @audio)
    {b, _} = RTP.encode(next, @audio)
    assert {:ok, %{payload_type: 9}} = Packet.decode(a)

    assert {:audio, %{codec: :g722, sample_rate: 16000, timestamp: 0}, rx} =
             RTP.receive_packet(state, @source, a)

    assert {:audio, %{timestamp: 20}, _} = RTP.receive_packet(rx, @source, b)
  end

  test "only the pinned peer and first SSRC deliver ordered PCMU through wraparound" do
    rtp = RTP.new(@peer)
    first = frame(65535, 4_294_967_136)
    assert {:drop, ^rtp} = RTP.receive_packet(rtp, {{127, 0, 0, 1}, 18002}, first)
    assert {:drop, ^rtp} = RTP.receive_packet(rtp, @source, <<1, 2>>)

    assert {:audio, %{timestamp: 0, payload: @audio}, one} =
             RTP.receive_packet(rtp, @source, first)

    assert {:drop, ^one} = RTP.receive_packet(one, @source, first)
    assert {:drop, ^one} = RTP.receive_packet(one, @source, frame(0, 0, 2))

    assert {:audio, %{timestamp: 20, sequence_number: 65536}, two} =
             RTP.receive_packet(one, @source, frame(0, 0))

    assert {:drop, ^two} = RTP.receive_packet(two, @source, first)
  end

  test "telephone events advance RTCP counts without changing speech jitter" do
    alias Vxpipe.Gateway.Telephony.SIP.RTCP
    {:audio, _, audio} = RTP.receive_packet(RTP.new(@peer), @source, frame(3, 40))
    stats = RTCP.observe(RTCP.new(), audio, 1000)
    {:digit, _, event} = RTP.receive_packet(audio, @source, digit(4))
    after_event = RTCP.observe(stats, event, 21000)
    assert after_event.received == 2
    assert after_event.jitter == stats.jitter
    assert after_event.transit == stats.transit
  end

  test "a failed SIP stream cannot acknowledge a briefing drain" do
    alias Vxpipe.Gateway.Telephony.SIP.Owner
    ref = make_ref()
    state = %{stream_id: "old", ending: true}

    assert {:noreply, ^state} =
             Owner.handle_info(
               {:vxpipe_playback_command, "old", :briefing_drain, self(), ref},
               state
             )

    assert_receive {:vxpipe_playback_ack, ^ref, {:error, :stream_unavailable}}
  end

  test "a valid telephone event outside the agreed set cannot trigger a digit" do
    state = RTP.new(Map.put(@peer, :digits, [1, 3, 4, 5]))
    assert {:drop, _} = RTP.receive_packet(state, @source, digit(4))
  end

  test "a repeated RFC 4733 end packet produces one keypad action" do
    state = RTP.new(@peer)
    assert {:digit, "#", state} = RTP.receive_packet(state, @source, digit(4))
    assert {:drop, _} = RTP.receive_packet(state, @source, digit(5))
  end

  test "a pending pickup is bounded and cannot start its own playout" do
    alias Vxpipe.Gateway.Telephony.SIP.Jitter
    epoch = make_ref()
    rtp = RTP.new(@peer)

    queue =
      Enum.reduce(1..10, %{}, fn seq, queue ->
        Jitter.enqueue(rtp, queue, @source, frame(seq, seq * 160), epoch, :pending)
      end)

    assert Enum.sort(Map.keys(queue)) == Enum.to_list(3..10)
    refute_receive {:playout, _}, 60
    expired = System.monotonic_time(:microsecond) - 161_000
    assert Jitter.release(%{1 => {@source, frame(1, 160), expired, epoch}}) == %{}
    refute_received {:playout, _}
  end

  test "a full pickup queue leaves space for live arrivals during reorder" do
    alias Vxpipe.Gateway.Telephony.SIP.Jitter
    epoch = make_ref()
    rtp = RTP.new(@peer)

    queue =
      Enum.reduce(1..8, %{}, fn seq, queue ->
        Jitter.enqueue(rtp, queue, @source, frame(seq, seq * 160), epoch, :pending)
      end)

    released = Jitter.release(queue)

    live =
      Enum.reduce(9..11, released, fn seq, queue ->
        Jitter.enqueue(
          rtp,
          queue,
          @source,
          frame(seq, seq * 160),
          epoch,
          Jitter.pickup_limit(released)
        )
      end)

    assert Enum.sort(Map.keys(live)) == Enum.to_list(1..11)
  end

  test "a late packet and the next on-time packet fit between pickup pops" do
    alias Vxpipe.Gateway.Telephony.SIP.Jitter
    epoch = make_ref()
    rtp = RTP.new(@peer)

    held =
      Enum.reduce(1..8, %{}, fn seq, queue ->
        Jitter.enqueue(rtp, queue, @source, frame(seq, seq * 160), epoch, :pending)
      end)

    limit = Jitter.pickup_limit(held)
    # Release at 143 ms, packet 9 at 160 ms, first pop at 183 ms.
    live = Jitter.enqueue(rtp, Jitter.release(held), @source, frame(9, 1440), epoch, limit)
    {_, rest} = Jitter.pop(live, 0, System.monotonic_time(:millisecond))
    limit = Jitter.after_pop(limit, rest)
    # Packet 10 is 4 ms late (184 ms), then packet 11 at 200 ms.
    queue =
      Enum.reduce(10..11, rest, fn seq, queue ->
        Jitter.enqueue(rtp, queue, @source, frame(seq, seq * 160), epoch, limit)
      end)

    assert Enum.sort(Map.keys(queue)) == Enum.to_list(2..11)
  end

  test "startup headroom ends when the queued pickup has drained" do
    alias Vxpipe.Gateway.Telephony.SIP.Jitter
    epoch = make_ref()
    rtp = RTP.new(@peer)

    limit = Jitter.after_pop(11, %{})
    assert limit == 8
    assert Jitter.after_pop(8, Map.new(1..10, &{&1, nil})) == 8

    burst =
      Enum.reduce(1..11, %{}, fn seq, queue ->
        Jitter.enqueue(rtp, queue, @source, frame(seq, seq * 160), epoch, limit)
      end)

    assert map_size(burst) == 8
  end

  test "a reordered missing packet closes the pickup gap even across sequence rollover" do
    alias Vxpipe.Gateway.Telephony.SIP.Jitter
    epoch = make_ref()
    rtp = RTP.new(@peer)

    for base <- [0, 65_532] do
      queue =
        Enum.reduce([1, 2, 3, 4, 5, 6, 7, 9, 8], %{}, fn n, queue ->
          seq = rem(base + n, 65536)
          Jitter.enqueue(rtp, queue, @source, frame(seq, n * 160), epoch, :pending)
        end)

      assert Map.has_key?(queue, rem(base + 8, 65536))
      refute Map.has_key?(queue, rem(base + 1, 65536))
    end
  end

  test "bounded pickup leaves room for playout while packets continue" do
    alias Vxpipe.Gateway.Telephony.SIP.Jitter
    epoch = make_ref()
    rtp = RTP.new(@peer)

    held =
      Enum.reduce(1..8, %{}, fn seq, queue ->
        Jitter.enqueue(rtp, queue, @source, frame(seq, seq * 160), epoch, :pending)
      end)

    limit = Jitter.pickup_limit(held)

    queue =
      Enum.reduce(9..10, Jitter.release(held), fn seq, queue ->
        Jitter.enqueue(rtp, queue, @source, frame(seq, seq * 160), epoch, limit)
      end)

    # First pop is due at 40 ms, with a new packet every 20 ms.
    start = System.monotonic_time(:millisecond) + 10_000

    {final, limit, _, _} =
      Enum.reduce(1..80, {queue, limit, start, 11}, fn seq, {queue, limit, deadline, incoming} ->
        {{_, bytes, _, _}, rest} = Jitter.pop(queue, seq - 1, deadline)
        assert bytes == frame(seq, seq * 160)
        limit = Jitter.after_pop(limit, rest)
        next = Jitter.next_deadline(deadline, map_size(rest))

        if start + (incoming - 10) * 20 <= next do
          packet = frame(incoming, incoming * 160)
          queued = Jitter.enqueue(rtp, rest, @source, packet, epoch, limit)
          assert Map.has_key?(queued, incoming)
          {queued, limit, next, incoming + 1}
        else
          {rest, limit, next, incoming}
        end
      end)

    assert limit == 8
    assert map_size(final) <= 8
  end

  test "a stalled pickup evicts expired packets as fresh speech arrives" do
    alias Vxpipe.Gateway.Telephony.SIP.Jitter
    epoch = make_ref()
    rtp = RTP.new(@peer)
    expired = System.monotonic_time(:microsecond) - 161_000
    full = Map.new(1..8, fn seq -> {seq, {@source, frame(seq, seq * 160), expired, epoch}} end)
    assert %{9 => _} = fresh = Jitter.enqueue(rtp, full, @source, frame(9, 1440), epoch, :pending)
    assert map_size(fresh) == 1
  end

  test "each playout advances the original deadline by exactly one frame" do
    alias Vxpipe.Gateway.Telephony.SIP.Jitter
    assert Jitter.next_deadline(-100, 7) == -80
  end

  test "room output has an independent SSRC and a 20 ms RTP clock" do
    {first, state} = RTP.encode(RTP.new(@peer), @audio)
    {second, _} = RTP.encode(state, @audio)
    assert {:ok, a} = Packet.decode(first)
    assert {:ok, b} = Packet.decode(second)
    assert a.payload == @audio and b.payload_type == 0
    assert b.ssrc == a.ssrc
    assert b.sequence_number == rem(a.sequence_number + 1, 65536)
    assert b.timestamp == rem(a.timestamp + 160, 4_294_967_296)
  end

  defp frame(sequence, ts, ssrc \\ 1) do
    Packet.new(@audio, sequence_number: sequence, timestamp: ts, ssrc: ssrc) |> Packet.encode()
  end

  defp digit(sequence) do
    Packet.new(<<11, 128, 0, 160>>,
      payload_type: 110,
      sequence_number: sequence,
      timestamp: 200,
      ssrc: 1
    )
    |> Packet.encode()
  end
end
