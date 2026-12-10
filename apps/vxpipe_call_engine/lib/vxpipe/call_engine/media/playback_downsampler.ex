defmodule Vxpipe.CallEngine.Media.PlaybackDownsampler do
  @moduledoc """
  Streaming mono s16le playback conversion from 24 to 16 kHz.

  Each output sample is centred on its input time with 48 samples (2 ms) of
  lookahead. Finish a complete utterance with `finish/1`; discard the state
  on interruption. Timestamps count output samples from the utterance start.
  """

  @half 48
  @padding :binary.copy(<<0, 0>>, @half)
  defstruct buffer: @padding, timestamp: 0

  def new, do: %__MODULE__{}

  def push(%__MODULE__{} = state, chunk) when is_binary(chunk) do
    {pcm, remaining, cursor} = produce(state.buffer <> chunk, state.timestamp, <<>>)
    {pcm, state.timestamp, %__MODULE__{buffer: :binary.copy(remaining), timestamp: cursor}}
  end

  def finish(%__MODULE__{} = state) when rem(byte_size(state.buffer), 2) == 0 do
    {pcm, _, _} = produce(state.buffer <> @padding, state.timestamp, <<>>)
    {pcm, state.timestamp}
  end

  defp produce(buffer, cursor, output) when byte_size(buffer) >= (2 * @half + 1) * 2 do
    phase = rem(cursor, 2)
    sample = convolve(buffer, phase) |> max(-32_768) |> min(32_767)
    step = (1 + phase) * 2
    <<_::binary-size(^step), rest::binary>> = buffer
    produce(rest, cursor + 1, <<output::binary, sample::little-signed-16>>)
  end

  defp produce(buffer, cursor, output), do: {output, buffer, cursor}

  # Two fractional phases of a Blackman-windowed 7.5 kHz low-pass. Compile
  # their constant coefficients into the dot products to avoid per-frame lists.
  for phase <- 0..1 do
    coefficients =
      for j <- 0..(2 * @half) do
        i = 2 * j - phase
        t = i - 2 * @half
        pi = :math.pi()
        cutoff = 15_000 / 48_000
        sinc = if t == 0, do: cutoff, else: :math.sin(pi * cutoff * t) / (pi * t)
        angle = pi * i / (2 * @half)
        window = 0.42 - 0.5 * :math.cos(angle) + 0.08 * :math.cos(2 * angle)
        if i < 0, do: 0.0, else: window * sinc
      end

    gain = Enum.sum(coefficients)
    terms = Macro.generate_arguments(2 * @half + 1, __MODULE__)
    fields = Enum.map(terms, fn x -> quote(do: unquote(x) :: little - signed - 16) end)

    # Q30 coefficients keep the accumulator within a BEAM small integer.
    # Both phases are symmetric about the sample time. Fold each pair once.
    last = 2 * @half
    scale = 1_073_741_824

    dot =
      Enum.reduce(phase..@half, quote(do: 0), fn i, sum ->
        x = Enum.at(terms, i)
        mirror = last + phase - i
        y = Enum.at(terms, mirror)
        coefficient = round(Enum.at(coefficients, i) * scale / gain)

        cond do
          coefficient == 0 -> sum
          i == mirror -> quote(do: unquote(sum) + unquote(x) * unquote(coefficient))
          true -> quote(do: unquote(sum) + (unquote(x) + unquote(y)) * unquote(coefficient))
        end
      end)

    defp convolve(<<unquote_splicing(fields), _::binary>>, unquote(phase)),
      do: Bitwise.bsr(unquote(dot) + 536_870_912, 30)
  end
end
