defmodule Vxpipe.CallEngine.Media.Ingress.WaitGap do
  @moduledoc """
  Keeps a bounded silence gap behind delayed caller audio. Merge consecutive
  timing frames in the ordinary delivery order. The gap has separate credit
  so it cannot use the caller's first frame after release.
  """
  alias Vxpipe.CallEngine.Media.{AudioFrame, DataGate, OpusSilence}
  alias Vxpipe.CallEngine.Media.Ingress.EndpointSilence

  # Up to eight packets, each at most 120 ms of Opus or one second of PCM. Keep no caller bytes.
  defstruct [:sample, :endpoint, count: 0, bytes: 0]

  def available?(gap, maximum), do: gap.bytes < min(maximum, 131_072)

  def acknowledge(gap, %{timing?: false}), do: gap
  def acknowledge(gap, flight), do: %{gap | count: gap.count - 1, bytes: gap.bytes - flight.bytes}

  def append(state, incoming, intervals) do
    frame = DataGate.silence(incoming)
    origin = state.audio_origin
    original = {state.queue, state.gap}
    limit = min(state.maximum_bytes, 131_072)

    sealed? = sealed_tail?(state)

    result =
      case :queue.out_r(state.queue) do
        {{:value, {old, ^intervals, ^origin, true}}, queue} when not sealed? ->
          case merge(old, frame) do
            nil ->
              add(original, {frame, intervals, origin, true}, limit)

            merged ->
              reduced = %{
                state.gap
                | count: state.gap.count - 1,
                  bytes: state.gap.bytes - AudioFrame.bytes(old)
              }

              add({queue, reduced}, {merged, intervals, origin, true}, limit)
          end

        _ ->
          add(original, {frame, intervals, origin, true}, limit)
      end

    case result do
      :full -> original
      {queue, gap} -> {queue, %{gap | endpoint: EndpointSilence.count(gap.endpoint, frame)}}
    end
  end

  defp sealed_tail?(%{endpoint_barrier: nil}), do: false

  defp sealed_tail?(%{endpoint_barrier: {_, _, remaining}} = state) do
    depth = :queue.len(state.queue) + if(state.in_flight, do: 1, else: 0)
    sealed?(remaining, depth)
  end

  @doc false
  def sealed?(remaining, depth), do: remaining >= depth

  defp add({queue, gap}, {frame, _, _, _} = envelope, limit) do
    total = gap.bytes + AudioFrame.bytes(frame)

    if fits?(gap.count, total, limit),
      do: {:queue.in(envelope, queue), %{gap | count: gap.count + 1, bytes: total}},
      else: :full
  end

  @doc false
  def fits?(count, total, limit), do: total <= limit and count < 8

  defp merge(%{codec: codec} = first, %{codec: codec} = next) do
    payload =
      case codec do
        :opus ->
          OpusSilence.join(first.payload, next.payload)

        :linear16 ->
          if byte_size(first.payload) + byte_size(next.payload) <=
               2 * first.sample_rate * first.channels,
             do: first.payload <> next.payload
      end

    if payload do
      pcm =
        case {first.activity_pcm, next.activity_pcm} do
          {%{payload: a} = old, %{payload: b}} -> %{old | payload: a <> b}
          _ -> nil
        end

      %{first | payload: payload, activity_pcm: pcm}
    end
  end

  defp merge(_, _), do: nil
end
