defmodule Vxpipe.Gateway.Telephony.SIP.Jitter do
  @moduledoc "Small reorder window for one 20 ms stream. Stale and duplicate packets never extend it."

  def enqueue(
        rtp,
        queue,
        source,
        <<2::2, _::14, seq::16, _::32, ssrc::32, _::binary>> = raw,
        epoch,
        entry
      )
      when byte_size(raw) <= 1500 do
    delta = if rtp.sequence, do: Integer.mod(seq - rtp.sequence, 65536), else: 1

    if source == {rtp.peer.ip, rtp.peer.port} and rtp.source in [nil, ssrc] and delta in 1..32767 do
      insert(queue, seq, {source, raw, System.monotonic_time(:microsecond), epoch}, entry)
    else
      queue
    end
  end

  def enqueue(_, queue, _, _, _, _), do: queue

  # Pickup may already have eight 20 ms frames when the bridge opens.
  # Reserve room for arrivals during the reorder delay and its boundary.
  # Restore the normal limit once the backlog clears. Ordinary streams stay at eight.
  def pickup_limit(queue), do: max(8, min(11, map_size(queue) + 3))
  def after_pop(limit, rest), do: if(map_size(rest) < 8, do: 8, else: limit)

  defp insert(queue, seq, {_, _, now, _} = packet, :pending) do
    queue = fresh_packets(queue, now)
    recent = Map.put_new(queue, seq, packet)
    if map_size(recent) > 8, do: Map.delete(recent, oldest(recent)), else: recent
  end

  defp insert(queue, seq, packet, limit) when limit in 8..11 do
    if queue == %{}, do: schedule(System.monotonic_time(:millisecond) + 40)
    if map_size(queue) < limit, do: Map.put_new(queue, seq, packet), else: queue
  end

  # Compare within the short RTP window, including sequence rollover.
  defp oldest(queue) do
    Enum.reduce(Map.keys(queue), fn seq, first ->
      if Integer.mod(first - seq, 65536) in 1..32767, do: seq, else: first
    end)
  end

  # Preserve wire arrivals for RTCP. Only the exact admitted stream
  # starts playout, and a delayed handshake cannot release stale speech.
  def release(queue) do
    fresh = fresh_packets(queue, System.monotonic_time(:microsecond))
    if fresh != %{}, do: schedule(System.monotonic_time(:millisecond) + 40)
    fresh
  end

  defp fresh_packets(queue, now),
    do: Map.filter(queue, fn {_, {_, _, at, _}} -> fresh?(now - at) end)

  @doc false
  def fresh?(age), do: age >= 0 and age <= 160_000

  # Give the downstream mixer a frame 1 ms early while pickup exceeds
  # the normal limit. RTP timestamps and the 20 ms audio duration stay intact.
  def next_deadline(previous, size) when size >= 8, do: previous + 19
  def next_deadline(previous, _size), do: previous + 20

  defp schedule(at), do: Process.send_after(self(), {:playout, at}, at, abs: true)

  def pop(queue, sequence, deadline) do
    {seq, packet} =
      Enum.min_by(queue, fn {seq, {_, _, time, _}} ->
        if sequence, do: Integer.mod(seq - sequence, 65536), else: time
      end)

    rest = Map.delete(queue, seq)
    if rest != %{}, do: schedule(next_deadline(deadline, map_size(rest)))
    {packet, rest}
  end
end
