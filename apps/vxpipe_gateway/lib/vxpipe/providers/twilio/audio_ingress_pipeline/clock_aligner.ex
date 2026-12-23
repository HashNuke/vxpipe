defmodule Vxpipe.Providers.Twilio.AudioIngressPipeline.ClockAligner do
  @moduledoc false

  use Membrane.Filter

  alias Membrane.{Buffer, Time}
  alias Vxpipe.Providers.Twilio.PCMU.Format

  @frame_duration Time.milliseconds(20)

  def_input_pad(:input,
    accepted_format:
      any_of(%Format{sample_rate: 8_000, channels: 1}, %Membrane.RawAudio{
        sample_format: :s16le,
        channels: 1
      }),
    flow_control: :auto
  )

  def_output_pad(:output,
    accepted_format:
      any_of(%Format{sample_rate: 8_000, channels: 1}, %Membrane.RawAudio{
        sample_format: :s16le,
        channels: 1
      }),
    flow_control: :auto
  )

  def_options(
    clock_origin_ms: [spec: integer()],
    align_forward: [spec: boolean(), default: false]
  )

  @impl true
  def handle_init(_context, options) do
    {[],
     %{
       clock_origin_ms: options.clock_origin_ms,
       align_forward: options.align_forward,
       offset: nil
     }}
  end

  @impl true
  def handle_stream_format(:input, format, _context, state) do
    {[stream_format: {:output, format}], state}
  end

  @impl true
  def handle_buffer(:input, %Buffer{} = buffer, _context, %{offset: nil} = state) do
    received_at = Map.fetch!(buffer.metadata, :received_at)
    room_time = received_at |> Kernel.-(state.clock_origin_ms) |> max(0) |> milliseconds()
    # Rounding down across the opening boundary would suppress the first frame.
    offset = align_to_frame(room_time, state.align_forward) - buffer.pts

    {[buffer: {:output, shift(buffer, offset)}], %{state | offset: offset}}
  end

  def handle_buffer(:input, %Buffer{} = buffer, _context, state) do
    {[buffer: {:output, shift(buffer, state.offset)}], state}
  end

  defp milliseconds(value), do: Time.milliseconds(value)
  defp align_to_frame(timestamp, true), do: align_to_frame(timestamp + @frame_duration - 1, false)
  defp align_to_frame(timestamp, false), do: div(timestamp, @frame_duration) * @frame_duration
  defp shift(%Buffer{} = buffer, offset), do: %{buffer | pts: max(buffer.pts + offset, 0)}
end
