defmodule Vxpipe.Gateway.Telephony.SIP.Output do
  @moduledoc false
  alias Vxpipe.Providers.Twilio.AudioOutputPipeline
  alias Vxpipe.Gateway.Telephony.SIP.MediaSink

  def start_link(options) do
    raw = Vxpipe.Gateway.Telephony.SIP.G722.active?(options[:socket_owner], options[:stream_id])

    AudioOutputPipeline.start_link(
      Keyword.merge(options, sink_module: MediaSink, raw_output: raw)
    )
  end

  defdelegate push(id, frame), to: AudioOutputPipeline
end
