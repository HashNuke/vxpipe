defmodule Vxpipe.Providers.Twilio.PCMU.Downsampler do
  @moduledoc false

  use Membrane.Filter

  alias Membrane.{Buffer, RawAudio}
  alias Vxpipe.Providers.Twilio.PCMU.RateConverter

  def_input_pad(:input,
    accepted_format:
      %RawAudio{sample_format: :s16le, sample_rate: rate, channels: 1}
      when rate in [16_000, 48_000],
    flow_control: :auto
  )

  def_output_pad(:output,
    accepted_format: %RawAudio{sample_format: :s16le, sample_rate: 8_000, channels: 1},
    flow_control: :auto
  )

  @impl true
  def handle_init(_context, _options), do: {[], %{remainder: <<>>}}

  @impl true
  def handle_stream_format(:input, %RawAudio{sample_rate: rate}, _context, _state) do
    format = %RawAudio{sample_format: :s16le, sample_rate: 8_000, channels: 1}
    {[stream_format: {:output, format}], %{rate: rate, remainder: <<>>}}
  end

  @impl true
  def handle_buffer(:input, %Buffer{} = buffer, _context, state) do
    {:ok, payload, remainder} =
      RateConverter.downsample(buffer.payload, state.remainder, state.rate)

    actions = if payload == <<>>, do: [], else: [buffer: {:output, %{buffer | payload: payload}}]
    {actions, %{state | remainder: remainder}}
  end
end
