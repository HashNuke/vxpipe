defmodule Vxpipe.Gateway.AudioQuality.Stream do
  @moduledoc "Cumulative observation at one point on a media leg."
  alias Vxpipe.Gateway.AudioQuality.Reception

  @stale_ms 10_000

  def new(kind, rate) do
    %{
      epoch: Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false),
      kind: kind,
      source: nil,
      pending_at: nil,
      first: nil,
      last: nil,
      reception: Reception.new(rate),
      underruns: nil,
      missing_ms: nil,
      sequence: 0
    }
  end

  def observe(stream, {:packet, source, seq, ts, arrival}) do
    result = Reception.packet(stream.reception, seq, ts, arrival)
    update(stream, source, result, System.convert_time_unit(arrival, :microsecond, :millisecond))
  end

  def observe(stream, {:report, source, _tx, seq, loss, jitter, at}) do
    update(stream, source, Reception.report(stream.reception, seq, loss, jitter), at)
  end

  def observe(stream, {:playout, gap, at}) do
    {:ok,
     %{
       stream
       | first: stream.first || at,
         last: at,
         underruns: (stream.underruns || 0) + if(gap > 0, do: 1, else: 0),
         missing_ms: (stream.missing_ms || 0) + gap
     }}
  end

  defp update(stream, source, {status, reception}, at) do
    case {stream.source, status} do
      {same, :ok} when same in [nil, source] ->
        accepted(stream, source, reception, at)

      {^source, :restart} ->
        fresh = new(stream.kind, reception.rate)

        {:restart,
         %{fresh | source: source, first: stream.pending_at || at, last: at, reception: reception}}

      _ ->
        :new_source
    end
  end

  defp accepted(stream, source, reception, at) do
    cond do
      reception.candidate != nil ->
        {:ok, %{stream | reception: reception, pending_at: at}}

      stream.kind == :inbound and stream.reception.received == reception.received ->
        {:ok, %{stream | reception: reception, pending_at: nil}}

      true ->
        {:ok,
         %{
           stream
           | source: source,
             first: stream.first || at,
             last: at,
             pending_at: nil,
             reception: reception
         }}
    end
  end

  def snapshot(stream, identity, now, final, partial) do
    identity
    |> Map.merge(Reception.metrics(stream.reception))
    |> Map.merge(%{
      direction: if(stream.kind == :inbound, do: :inbound, else: :outbound),
      observation: if(stream.kind == :remote, do: :remote, else: :local),
      stream_epoch: stream.epoch,
      sequence: stream.sequence + 1,
      start_ms: stream.first || now,
      end_ms: stream.last || now,
      final: final,
      partial: partial,
      stale: stream.last != nil and now - stream.last >= @stale_ms,
      buffer: if(stream.kind == :playout, do: "direct_playout"),
      underruns: stream.underruns,
      missing_audio_ms: stream.missing_ms
    })
  end
end
