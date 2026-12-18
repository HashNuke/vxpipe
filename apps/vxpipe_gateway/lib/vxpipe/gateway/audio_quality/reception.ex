defmodule Vxpipe.Gateway.AudioQuality.Reception do
  @moduledoc """
  One receiver's cumulative interval. A rolling bitmap admits unique late
  packets within 512 sequence positions. Two consecutive outliers establish
  a fresh epoch. RTP arrival times are monotonic microseconds.
  """
  import Bitwise

  @window 512
  @mask (1 <<< @window) - 1
  @timestamp_modulus 4_294_967_296

  defstruct [
    :rate,
    :high,
    :candidate,
    :previous,
    :baseline,
    :jitter,
    :peak,
    expected: 0,
    received: 0,
    seen: 0
  ]

  def new(rate), do: %__MODULE__{rate: rate}

  def packet(%{high: nil} = state, seq, timestamp, arrival) do
    {:ok, accept(%{state | high: seq, expected: 1, seen: 1}, timestamp, arrival)}
  end

  def packet(state, seq, timestamp, arrival) do
    delta = signed_delta(seq, state.high, 65_536)

    cond do
      delta in 1..2999 ->
        next = %{
          state
          | high: seq,
            expected: state.expected + delta,
            seen: (state.seen <<< delta &&& @mask) ||| 1
        }

        {:ok, accept(next, timestamp, arrival)}

      delta > -@window and delta <= 0 ->
        late(state, -delta, timestamp, arrival)

      true ->
        probation(state, seq, timestamp, arrival)
    end
  end

  defp late(state, distance, timestamp, arrival) do
    bit = 1 <<< distance

    if distance < state.expected and (state.seen &&& bit) == 0 do
      {:ok, accept(%{state | seen: state.seen ||| bit}, timestamp, arrival)}
    else
      {:ok, %{state | candidate: nil}}
    end
  end

  defp probation(%{candidate: {prior, ts, at}} = state, seq, timestamp, arrival)
       when rem(prior + 1, 65_536) == seq do
    {:ok, first} = packet(new(state.rate), prior, ts, at)
    {:ok, fresh} = packet(first, seq, timestamp, arrival)
    {:restart, fresh}
  end

  defp probation(state, seq, timestamp, arrival),
    do: {:ok, %{state | candidate: {seq, timestamp, arrival}}}

  defp accept(state, timestamp, arrival) do
    state = %{state | received: state.received + 1, candidate: nil}

    case {timestamp, state.previous} do
      {nil, _} ->
        # Telephone events share the sequence space, but repeat their timestamp.
        %{state | previous: nil}

      {_, nil} ->
        %{state | previous: {timestamp, arrival}}

      {_, {ts, at}} ->
        elapsed = (arrival - at) / 1000
        sent = signed_delta(timestamp, ts, @timestamp_modulus) * 1000 / state.rate
        jitter = state.jitter || 0.0
        estimate = jitter + (abs(elapsed - sent) - jitter) / 16
        set_jitter(%{state | previous: {timestamp, arrival}}, estimate)
    end
  end

  # RTCP's highest sequence number has an unknown origin. Only differences
  # between reports from the same receiver yield a defensible denominator.
  def report(state, seq, raw_loss, jitter) do
    # ExRTCP decodes the signed 24-bit cumulative count as unsigned.
    loss = signed_delta(raw_loss, 0, 16_777_216)
    delta = signed_delta(seq, state.high || seq, @timestamp_modulus)

    if delta < 0 do
      earlier_report(state, seq, raw_loss, jitter)
    else
      baseline = state.baseline || loss
      expected = state.expected + delta

      next = %{
        state
        | high: seq,
          candidate: nil,
          baseline: baseline,
          expected: expected,
          received: expected - (loss - baseline)
      }

      {:ok, set_jitter(next, jitter * 1000 / state.rate)}
    end
  end

  # A single older report can arrive out of order. Require a second
  # advancing report below the previous high before restarting.
  defp earlier_report(%{candidate: {prior, lost, ticks}} = state, seq, raw_loss, jitter)
       when prior < seq do
    {:ok, first} = report(new(state.rate), prior, lost, ticks)
    {:ok, fresh} = report(first, seq, raw_loss, jitter)
    {:restart, fresh}
  end

  defp earlier_report(state, seq, raw_loss, jitter),
    do: {:ok, %{state | candidate: {seq, raw_loss, jitter}}}

  defp set_jitter(state, estimate),
    do: %{state | jitter: estimate, peak: max(state.peak || 0.0, estimate)}

  defp signed_delta(value, prior, modulus) do
    half = div(modulus, 2)
    Integer.mod(value - prior + half, modulus) - half
  end

  def metrics(state) do
    counts =
      if valid_counts?(state.expected, state.received) do
        %{
          expected: state.expected,
          received: state.received,
          missing: state.expected - state.received
        }
      else
        %{expected: nil, received: nil, missing: nil}
      end

    Map.merge(counts, %{jitter_ms: state.jitter, peak_jitter_ms: state.peak})
  end

  @doc false
  def valid_counts?(expected, received),
    do: expected > 0 and received >= 0 and received <= expected
end
