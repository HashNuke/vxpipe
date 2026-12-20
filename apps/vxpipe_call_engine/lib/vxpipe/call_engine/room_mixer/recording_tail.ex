defmodule Vxpipe.CallEngine.RoomMixer.RecordingTail do
  @moduledoc false

  alias Vxpipe.CallEngine.RoomMixer.Fanout

  # This is a private snapshot. Live subscribers keep their queues, clock
  # and watermarks. Reuse normal routing and deduplication for the recorder.
  def collect(%{policy: %{effective: %{record_audio: true}}} = state, subscriber, cutoff_ms) do
    elapsed = elapsed_samples(cutoff_ms, state.clock_origin_ms, state.format.sample_rate)

    subscriptions =
      for {id, %{purpose: :recording, subscriber: ^subscriber} = entry} <-
            state.subscriptions.entries,
          into: %{} do
        {id, entry}
      end

    pending = buffered(state, subscriptions, elapsed)

    Map.new(subscriptions, fn {id, entry} ->
      frames =
        for frame <- :queue.to_list(entry.queue) ++ Map.fetch!(pending, id),
            samples = retained_samples(frame.timestamp, elapsed, state.format.frame_samples),
            samples > 0 do
          %{frame | payload: binary_part(frame.payload, 0, samples * frame.channels * 2)}
        end

      {id, frames}
    end)
  end

  def collect(_state, _subscriber, _cutoff_ms), do: %{}

  def elapsed_samples(cutoff, origin, _rate) when cutoff <= origin, do: 0
  def elapsed_samples(cutoff, origin, rate), do: div((cutoff - origin) * rate, 1_000)

  def retained_samples(start, cutoff, _count) when start >= cutoff, do: 0
  def retained_samples(start, cutoff, count) when cutoff - start < count, do: cutoff - start
  def retained_samples(_start, _cutoff, count), do: count

  defp buffered(state, subscriptions, elapsed) do
    ingress = state.buffer.buckets
    egress = state.recording_egress.buffer.buckets

    # Each timestamp gets a private queue bounded by the sources already
    # accepted for that instant. The recorder is waiting for the result, so
    # these private queues must not send availability notifications.
    entries =
      Map.new(subscriptions, fn {id, entry} ->
        {id, %{entry | notified?: true, queue: :queue.new()}}
      end)

    empty = Map.new(entries, fn {id, _} -> {id, []} end)

    (Map.keys(ingress) ++ Map.keys(egress))
    |> Enum.uniq()
    |> Enum.filter(&(&1 < elapsed))
    |> Enum.sort(:desc)
    |> Enum.reduce(empty, fn timestamp, pending ->
      input = Map.get(ingress, timestamp, %{})
      output = Map.get(egress, timestamp, %{})
      capacity = map_size(input) + map_size(output)

      {batch, _, _} =
        Fanout.deliver(
          [{timestamp, input}],
          [{timestamp, output}],
          %{state.subscriptions | entries: entries, maximum_frames: capacity},
          state.identity,
          state.format,
          state.policy,
          self()
        )

      Map.new(batch.entries, fn {id, entry} ->
        {id, :queue.to_list(entry.queue) ++ Map.fetch!(pending, id)}
      end)
    end)
  end
end
