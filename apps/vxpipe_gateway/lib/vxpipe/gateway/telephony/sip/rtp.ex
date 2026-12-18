defmodule Vxpipe.Gateway.Telephony.SIP.RTP do
  @moduledoc "One negotiated audio stream with independent inbound and outbound RTP clocks."

  alias ExRTP.Packet
  alias Vxpipe.Gateway.Telephony.SIP.SDP
  alias Vxpipe.CallEngine.Telephony.MediaPacket
  alias Vxpipe.Gateway.AudioQuality.Observer

  @sequence 65_536
  @clock 4_294_967_296
  @digits ~w(0 1 2 3 4 5 6 7 8 9 * # A B C D)

  def new(peer) do
    <<ssrc::32, sequence::16, timestamp::32>> = :crypto.strong_rand_bytes(10)

    %{
      peer: peer,
      codec: Map.get(peer, :codec, :pcmu),
      receive_pts: Map.get(peer, :receive_pts, [SDP.payload(Map.get(peer, :codec, :pcmu))]),
      pt: SDP.payload(Map.get(peer, :codec, :pcmu)),
      source: nil,
      sequence: nil,
      timestamp: nil,
      elapsed: 0,
      speech?: false,
      digit: nil,
      tx: %{at: nil, ssrc: ssrc, sequence: sequence, timestamp: timestamp, packets: 0}
    }
  end

  def encode(%{tx: tx} = state, <<_::1280>> = audio) do
    now = System.monotonic_time(:microsecond)
    gap = if tx.at, do: div(now - tx.at, 125), else: 0
    tx = if gap > 320, do: %{tx | timestamp: rem(tx.timestamp + gap - 160, @clock)}, else: tx

    packet =
      Packet.new(audio,
        payload_type: state.pt,
        ssrc: tx.ssrc,
        sequence_number: tx.sequence,
        timestamp: tx.timestamp,
        marker: tx.packets == 0 or gap > 320
      )

    next = %{
      tx
      | at: now,
        sequence: rem(tx.sequence + 1, @sequence),
        timestamp: rem(tx.timestamp + 160, @clock),
        packets: tx.packets + 1
    }

    {Packet.encode(packet), %{state | tx: next}}
  end

  # Observe arrival before the reorder queue discards late packets. The
  # socket owner has already checked the endpoint and authenticated SRTP.
  def observe(nil, _, _), do: :ok

  def observe(observer, state, raw) when byte_size(raw) <= 1500 do
    arrival = System.monotonic_time(:microsecond)

    with {:ok, packet} <- Packet.decode(raw),
         true <- state.source in [nil, packet.ssrc] do
      # Comfort noise, telephone events and other payload types still
      # consume sequence numbers. Only negotiated audio informs jitter.
      timestamp =
        if packet.payload_type in state.receive_pts and byte_size(packet.payload) == 160,
          do: packet.timestamp

      Observer.packet(observer, packet.ssrc, packet.sequence_number, timestamp, arrival)
    end
  end

  def observe(_, _, _), do: :ok

  def receive_packet(%{peer: peer} = state, source, raw) do
    with {:ok, packet} <- Packet.decode(raw),
         true <-
           source_allowed?(source == {peer.ip, peer.port}, state.source in [nil, packet.ssrc]),
         {:ok, seq} <- advance(state.sequence, packet.sequence_number, @sequence) do
      deliver(packet, %{state | sequence: seq, source: packet.ssrc}, state)
    else
      _ -> {:drop, state}
    end
  end

  def source_allowed?(true, true), do: true
  def source_allowed?(_, _), do: false

  defp advance(nil, first, _), do: {:ok, first}

  defp advance(previous, current, modulus) do
    delta = Integer.mod(current - previous, modulus)
    if delta > 0 and delta < div(modulus, 2), do: {:ok, previous + delta}, else: :stale
  end

  defp deliver(%Packet{payload_type: pt, payload: <<_::1280>> = audio} = packet, state, old) do
    codec = if pt == 9, do: :g722, else: :pcmu

    case pt in state.receive_pts && advance(state.timestamp, packet.timestamp, @clock) do
      {:ok, timestamp} ->
        elapsed = state.elapsed + timestamp - (state.timestamp || timestamp)

        frame = %MediaPacket{
          codec: codec,
          sample_rate: if(codec == :g722, do: 16_000, else: 8000),
          channels: 1,
          timestamp: div(elapsed, 8),
          sequence_number: state.sequence,
          payload: audio
        }

        {:audio, frame, %{state | timestamp: timestamp, elapsed: elapsed, speech?: true}}

      _ ->
        {:drop, old}
    end
  end

  defp deliver(
         %Packet{
           payload_type: pt,
           timestamp: ts,
           payload: <<event, 1::1, 0::1, _::6, duration::16>>
         },
         %{peer: %{dtmf: pt}} = state,
         _
       )
       when event < 16 and duration > 0 do
    state = %{state | speech?: false}

    unless permitted_digit?(
             event in Map.get(state.peer, :digits, 0..15),
             state.digit == {ts, event}
           ) do
      {:drop, state}
    else
      {:digit, Enum.at(@digits, event), %{state | digit: {ts, event}}}
    end
  end

  defp deliver(_, _, old), do: {:drop, old}

  @doc false
  def permitted_digit?(true, false), do: true
  def permitted_digit?(_, _), do: false
end
