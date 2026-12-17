defmodule Vxpipe.CallEngine.Diagnostics.ProbeEvidence do
  @moduledoc "Rolling per-stage evidence. Keep original packet boundaries and monotonic sample times."
  alias Vxpipe.CallEngine.Diagnostics.ProbePort

  @caller [:caller_rtp, :normalized_input, :stt_accepted, :native_accepted]
  @reply [:provider_reply, :converted_reply, :egress_pcm, :egress_rtp]
  @duration_us 10_000_000
  @maximum_frames 512
  @maximum_bytes 1_048_576

  def new do
    Map.new(
      @caller ++ @reply,
      &{&1, %{frames: 0, queue: :queue.new(), count: 0, bytes: 0, duration: 0}}
    )
  end

  def append(evidence, stage, packet) do
    Map.update!(evidence, stage, fn row ->
      row = %{row | frames: row.frames + 1}
      if packet, do: push(row, packet), else: row
    end)
  end

  def project(evidence, port, status, permitted?) do
    lost = ProbePort.observer_dropped(port)
    raw = port.scope.recording and permitted?

    stages =
      for stage <- @caller ++ @reply do
        row = Map.fetch!(evidence, stage)
        excluded = ProbePort.excluded(port, stage)
        dropped = ProbePort.observer_dropped(port, stage)

        %{
          direction: if(stage in @caller, do: "caller", else: "reply"),
          stage: Atom.to_string(stage),
          frames: row.frames,
          excluded: excluded,
          observer_dropped: dropped,
          coverage: coverage(row.frames, row.count, raw, dropped + excluded),
          windows: if(raw, do: windows(row.queue), else: [])
        }
      end

    %{
      connection_id: ProbePort.connection_id(port),
      status: Atom.to_string(status),
      recording: raw,
      observer_dropped: lost,
      excluded: ProbePort.excluded(port),
      held_input_frames: ProbePort.held_input_frames(port),
      stages: stages
    }
  end

  @doc false
  def coverage(0, _, _, _), do: "unavailable"
  def coverage(_, _, false, _), do: "withheld"
  def coverage(frames, count, true, lost) when lost > 0 or count < frames, do: "partial"
  def coverage(_, _, true, _), do: "observed"

  defp windows(queue) do
    queue
    |> :queue.to_list()
    |> Enum.sort_by(& &1.at_us)
    |> Enum.map(fn %{data: bytes} = packet ->
      packet |> Map.delete(:data) |> Map.put(:data_b64, Base.encode64(bytes))
    end)
  end

  defp push(row, packet) do
    row = %{
      row
      | queue: :queue.in(packet, row.queue),
        count: row.count + 1,
        bytes: row.bytes + byte_size(packet.data),
        duration: row.duration + duration(packet)
    }

    trim(row, packet.at_us)
  end

  defp trim(row, now) do
    {:value, first} = :queue.peek(row.queue)

    if row.count > @maximum_frames or row.bytes > @maximum_bytes or
         row.duration > @duration_us or now - first.at_us >= @duration_us do
      trim(
        %{
          row
          | queue: :queue.drop(row.queue),
            count: row.count - 1,
            bytes: row.bytes - byte_size(first.data),
            duration: row.duration - duration(first)
        },
        now
      )
    else
      row
    end
  end

  defp duration(packet), do: div(packet.samples * 1_000_000 + packet.rate - 1, packet.rate)
end
