defmodule Vxpipe.CallEngine.OpeningAudio.Asset do
  @moduledoc false

  @derive {Inspect, only: [:codec, :sample_rate, :channels, :byte_order, :duration_ms]}
  @enforce_keys [:codec, :sample_rate, :channels, :byte_order, :duration_ms, :payload]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          codec: :linear16,
          sample_rate: 16_000 | 48_000,
          channels: 1,
          byte_order: :little,
          duration_ms: non_neg_integer(),
          payload: binary()
        }

  alias Vxpipe.CallEngine.Media.PCMResampler

  # Windowed-sinc low-pass before decimating cached 48 kHz assets by three.
  @half 96
  @coefficients (for offset <- -@half..@half do
                   cutoff = 7500 / 48000

                   sinc =
                     if offset == 0,
                       do: 2 * cutoff,
                       else: :math.sin(2 * :math.pi() * cutoff * offset) / (:math.pi() * offset)

                   window =
                     0.42 + 0.5 * :math.cos(:math.pi() * offset / @half) +
                       0.08 * :math.cos(2 * :math.pi() * offset / @half)

                   sinc * window
                 end)

  def at_rate(%__MODULE__{sample_rate: rate} = asset, rate), do: asset

  def at_rate(%__MODULE__{sample_rate: 48_000} = asset, 16_000) do
    padding = :binary.copy(<<0, 0>>, @half)
    pcm = padding <> asset.payload <> padding
    count = div(byte_size(asset.payload) + 5, 6)

    payload =
      for index <- 0..(count - 1)//1, into: <<>> do
        sample = convolve(pcm, index * 6) |> round() |> max(-32768) |> min(32767)
        <<sample::little-signed-16>>
      end

    %{asset | payload: payload, sample_rate: 16_000}
  end

  def at_rate(%__MODULE__{sample_rate: 16_000} = asset, 48_000) do
    {payload, _} = PCMResampler.resample(asset.payload, 0, 16_000, 48_000)
    %{asset | sample_rate: 48_000, payload: payload}
  end

  defp convolve(pcm, offset) do
    <<_::binary-size(^offset), window::binary>> = pcm
    dot_product(window)
  end

  # Compile the fixed taps into a single binary match and ordered dot product.
  # Each cached sample otherwise traverses a 193-element coefficient list.
  samples = Macro.generate_arguments(length(@coefficients), __MODULE__)
  fields = Enum.map(samples, fn sample -> quote(do: unquote(sample) :: little - signed - 16) end)

  dot =
    Enum.zip_reduce(samples, @coefficients, quote(do: 0.0), fn sample, coefficient, sum ->
      quote(do: unquote(sum) + unquote(sample) * unquote(coefficient))
    end)

  defp dot_product(<<unquote_splicing(fields), _::binary>>), do: unquote(dot)
end
