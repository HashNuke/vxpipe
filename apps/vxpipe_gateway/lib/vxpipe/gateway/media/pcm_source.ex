defmodule Vxpipe.Gateway.Media.PCMSource do
  @moduledoc false

  use Membrane.Source

  alias Membrane.{Buffer, RawAudio, Time}
  alias Vxpipe.CallEngine.Media.MixedFrame
  alias Vxpipe.Gateway.Media.PlaybackFrame

  def_options(sample_rate: [spec: pos_integer(), default: 48_000])

  def_output_pad(:output,
    accepted_format: %RawAudio{sample_format: :s16le, channels: 1},
    flow_control: :push
  )

  @impl true
  def handle_playing(_context, state) do
    stream_format = %RawAudio{sample_format: :s16le, sample_rate: state.sample_rate, channels: 1}
    {[stream_format: {:output, stream_format}], state}
  end

  @impl true
  def handle_parent_notification({:push, %MixedFrame{} = frame}, _context, state) do
    push(frame, state)
  end

  def handle_parent_notification({:push, %PlaybackFrame{} = frame}, _context, state) do
    push(frame, state)
  end

  defp probe_metadata(%PlaybackFrame{probe: token}) when is_reference(token), do: %{probe: token}
  defp probe_metadata(_), do: %{}

  defp push(frame, state) do
    buffer = %Buffer{
      payload: frame.payload,
      metadata: probe_metadata(frame),
      pts: div(frame.timestamp * Time.second(), frame.sample_rate)
    }

    {[buffer: {:output, buffer}], state}
  end
end
