defmodule Vxpipe.Gateway.Telephony.SIP.MediaSink do
  @moduledoc false

  use Membrane.Sink

  alias Membrane.{Buffer, Time}
  alias Vxpipe.Providers.Twilio.PCMU.Format

  @encoded_sample_rate 8_000

  def_options(
    room_sample_rate: [spec: pos_integer(), default: 48_000],
    socket_owner: [spec: pid()],
    stream_id: [spec: String.t()]
  )

  def_input_pad(:input,
    accepted_format:
      any_of(%Format{sample_rate: @encoded_sample_rate, channels: 1}, %Membrane.RawAudio{
        sample_format: :s16le,
        channels: 1
      }),
    flow_control: :push
  )

  @impl true
  def handle_buffer(
        :input,
        %Buffer{} = buffer,
        %{pads: %{input: %{stream_format: %Membrane.RawAudio{sample_rate: rate}}}},
        state
      ) do
    {pcm, _} = Vxpipe.CallEngine.Media.PCMResampler.resample(buffer.payload, 0, rate, 16000)
    send(state.socket_owner, {:sip_pcm, state.stream_id, pcm, Map.get(buffer.metadata, :probe)})
    timestamp = Time.as_seconds(buffer.pts * state.room_sample_rate, :round)
    {[notify_parent: {:sent, timestamp}], state}
  end

  def handle_buffer(:input, %Buffer{} = buffer, _context, state) do
    case buffer.metadata do
      %{probe: token} when is_reference(token) ->
        send(state.socket_owner, {:sip_audio, state.stream_id, buffer.payload, token})

      _ ->
        send(state.socket_owner, {:sip_audio, state.stream_id, buffer.payload})
    end

    timestamp = Time.as_seconds(buffer.pts * state.room_sample_rate, :round)

    {[notify_parent: {:sent, timestamp}], state}
  end
end
