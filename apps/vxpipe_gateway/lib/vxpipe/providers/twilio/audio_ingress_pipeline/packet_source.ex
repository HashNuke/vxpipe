defmodule Vxpipe.Providers.Twilio.AudioIngressPipeline.PacketSource do
  @moduledoc false

  use Membrane.Source

  alias Membrane.{Buffer, Time}
  alias Vxpipe.CallEngine.Media.AudioFrame
  alias Vxpipe.Gateway.Media.InputPrepared

  def_options(
    raw_rate: [spec: pos_integer() | nil, default: nil],
    preparation_reference: [spec: reference()]
  )

  @impl true
  def handle_init(_context, options) do
    {[], options}
  end

  alias Vxpipe.Providers.Twilio.PCMU.Format

  def_output_pad(:output,
    accepted_format:
      any_of(%Format{sample_rate: 8_000, channels: 1}, %Membrane.RawAudio{
        sample_format: :s16le,
        channels: 1
      }),
    flow_control: :push
  )

  @impl true
  def handle_playing(_context, state) do
    event = %InputPrepared{reference: state.preparation_reference}

    format =
      if state.raw_rate,
        do: %Membrane.RawAudio{sample_format: :s16le, channels: 1, sample_rate: state.raw_rate},
        else: %Format{sample_rate: 8_000, channels: 1}

    {[
       stream_format: {:output, format},
       event: {:output, event}
     ], state}
  end

  @impl true
  def handle_parent_notification({:push, %AudioFrame{} = frame}, _context, state) do
    payload =
      if state.raw_rate do
        {pcm, _} =
          Vxpipe.CallEngine.Media.PCMResampler.resample(
            frame.payload,
            frame.timestamp * 16,
            16000,
            state.raw_rate
          )

        pcm
      else
        frame.payload
      end

    buffer = %Buffer{
      payload: payload,
      pts: Time.milliseconds(frame.timestamp),
      metadata: %{received_at: frame.received_at}
    }

    {[buffer: {:output, buffer}], state}
  end
end
