defmodule Vxpipe.Providers.Twilio.PCMU.Upsampler do
  @moduledoc false

  use Membrane.Filter

  alias Membrane.{Buffer, RawAudio}
  alias Vxpipe.Providers.Twilio.PCMU.RateConverter

  def_options(sample_rate: [spec: pos_integer(), default: 48_000])

  def_input_pad(:input,
    accepted_format: %RawAudio{sample_format: :s16le, sample_rate: 8_000, channels: 1},
    flow_control: :auto
  )

  def_output_pad(:output,
    accepted_format:
      %RawAudio{sample_format: :s16le, sample_rate: rate, channels: 1}
      when rate in [16_000, 48_000],
    flow_control: :auto
  )

  @impl true
  def handle_init(_context, options), do: {[], %{previous: nil, sample_rate: options.sample_rate}}

  @impl true
  def handle_stream_format(:input, %RawAudio{}, _context, state) do
    format = %RawAudio{sample_format: :s16le, sample_rate: state.sample_rate, channels: 1}
    {[stream_format: {:output, format}], state}
  end

  @impl true
  def handle_buffer(:input, %Buffer{} = buffer, _context, state) do
    {:ok, payload, previous} =
      RateConverter.upsample(buffer.payload, state.previous, state.sample_rate)

    {[buffer: {:output, %{buffer | payload: payload}}], %{state | previous: previous}}
  end
end
