defmodule Vxpipe.Gateway.WebRTC.OpusEncoder do
  @moduledoc false

  alias Membrane.Opus.Encoder.Native

  @application_voip 2_048
  @automatic_bitrate -1_000
  @channels 1
  @signal_voice 3_001
  def new(options) do
    rate = Keyword.get(options, :sample_rate, 48_000)
    native = Native.create(rate, @channels, @application_voip, @automatic_bitrate, @signal_voice)
    {:ok, {native, rate}}
  rescue
    _exception -> {:error, :encoder_unavailable}
  end

  def encode({_native, rate} = encoder, pcm), do: encode(encoder, pcm, div(rate, 50))

  def encode({native, rate}, pcm, samples)
      when is_integer(samples) and
             (samples * 400) in [rate, rate * 2, rate * 4, rate * 8, rate * 16, rate * 24] and
             is_binary(pcm) and byte_size(pcm) == samples * @channels * 2 do
    case Native.encode_packet(native, pcm, samples) do
      {:ok, opus} when is_binary(opus) and byte_size(opus) > 0 -> {:ok, opus}
      {:error, _reason} -> {:error, :encode_failed}
    end
  end

  def encode(_encoder, _pcm, _samples), do: {:error, :invalid_pcm_frame}
end
