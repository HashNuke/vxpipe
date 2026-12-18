defmodule Vxpipe.Gateway.Telephony.SIP.RTCP do
  @moduledoc "RFC 3550 reports for a two-party, non-multiplexed 8 kHz RTP clock session."
  alias ExRTCP.CompoundPacket
  alias ExRTCP.Packet.{Goodbye, ReceiverReport, ReceptionReport, SenderReport, SourceDescription}
  alias ExRTCP.Packet.SourceDescription.Chunk
  alias Vxpipe.Gateway.AudioQuality.Observer

  defstruct [
    :first,
    :last,
    :transit,
    :sender,
    :cname,
    received: 0,
    prior: 0,
    prior_loss: 0,
    jitter: 0.0,
    sent: 0
  ]

  def new do
    %__MODULE__{cname: Base.url_encode64(:crypto.strong_rand_bytes(12))}
  end

  def observe(stats, %{sequence: nil}, _), do: stats
  def observe(%{last: last} = stats, %{sequence: last}, _), do: stats

  def observe(stats, %{speech?: false, sequence: seq}, _) do
    %{stats | first: stats.first || seq, last: seq, received: stats.received + 1}
  end

  def observe(stats, rtp, arrival) do
    transit = div(arrival, 125) - (rtp.timestamp || 0)
    delta = abs(transit - (stats.transit || transit))

    %{
      stats
      | first: stats.first || rtp.sequence,
        last: rtp.sequence,
        received: stats.received + 1,
        transit: transit,
        jitter: stats.jitter + (delta - stats.jitter) / 16
    }
  end

  def receive_report(stats, source, raw, quality) when byte_size(raw) <= 1500 do
    case CompoundPacket.decode(raw) do
      {:ok, packets} ->
        Enum.each(packets, &Observer.rtcp(quality, &1))
        remember_sender(stats, source, packets)

      _ ->
        stats
    end
  end

  def receive_report(stats, _, _, _), do: stats

  defp remember_sender(stats, source, [%SenderReport{ssrc: source, ntp_timestamp: ntp} | _]) do
    %{stats | sender: {rem(div(ntp, 65536), 4_294_967_296), System.monotonic_time(:microsecond)}}
  end

  defp remember_sender(stats, _, _), do: stats

  def report(stats, rtp, final?) do
    tx = rtp.tx
    {reports, stats} = reception(stats, rtp.source)

    report =
      if tx.packets > stats.sent do
        ntp =
          div(
            (System.system_time(:microsecond) + 2_208_988_800_000_000) * 4_294_967_296,
            1_000_000
          )

        ticks = div(System.monotonic_time(:microsecond) - tx.at, 125)

        %SenderReport{
          ssrc: tx.ssrc,
          ntp_timestamp: ntp,
          rtp_timestamp: Integer.mod(tx.timestamp - 160 + ticks, 4_294_967_296),
          packet_count: tx.packets,
          octet_count: tx.packets * 160,
          reports: reports
        }
      else
        %ReceiverReport{ssrc: tx.ssrc, reports: reports}
      end

    item = %Chunk.Item{type: :cname, text: stats.cname}
    description = %SourceDescription{chunks: [%Chunk{ssrc: tx.ssrc, items: [item]}]}
    bye = if final?, do: [%Goodbye{sources: [tx.ssrc]}], else: []
    {CompoundPacket.encode([report, description | bye]), %{stats | sent: tx.packets}}
  end

  defp reception(stats, nil), do: {[], stats}

  defp reception(stats, source) do
    expected = stats.last - stats.first + 1
    loss = expected - stats.received
    fraction = div(256 * (loss - stats.prior_loss), max(1, expected - stats.prior))

    {sr, delay} =
      case stats.sender do
        nil -> {0, 0}
        {sr, at} -> {sr, div((System.monotonic_time(:microsecond) - at) * 65536, 1_000_000)}
      end

    report = %ReceptionReport{
      ssrc: source,
      fraction_lost: min(255, fraction),
      total_lost: min(loss, 8_388_607),
      last_sequence_number: rem(stats.last, 4_294_967_296),
      jitter: round(stats.jitter),
      last_sr: sr,
      delay: delay
    }

    {[report], %{stats | prior: expected, prior_loss: loss}}
  end
end
