defmodule Vxpipe.Gateway.Telephony.SIP.Jitter do
  @moduledoc "Small reorder window for one 20 ms stream. Stale and duplicate packets never extend it."

  def enqueue(
        rtp,
        queue,
        source,
        <<2::2, _::14, seq::16, _::32, ssrc::32, _::binary>> = raw,
        epoch
      )
      when byte_size(raw) <= 1500 and map_size(queue) < 8 do
    delta = if rtp.sequence, do: Integer.mod(seq - rtp.sequence, 65536), else: 1

    if source == {rtp.peer.ip, rtp.peer.port} and rtp.source in [nil, ssrc] and delta in 1..32767 do
      if queue == %{}, do: schedule(System.monotonic_time(:millisecond) + 40)
      Map.put_new(queue, seq, {source, raw, System.monotonic_time(:microsecond), epoch})
    else
      queue
    end
  end

  def enqueue(_, queue, _, _, _), do: queue

  def next_deadline(previous), do: previous + 20

  defp schedule(at), do: Process.send_after(self(), {:playout, at}, at, abs: true)

  def pop(queue, sequence, deadline) do
    {seq, packet} =
      Enum.min_by(queue, fn {seq, {_, _, time, _}} ->
        if sequence, do: Integer.mod(seq - sequence, 65536), else: time
      end)

    rest = Map.delete(queue, seq)
    if rest != %{}, do: schedule(next_deadline(deadline))
    {packet, rest}
  end
end
