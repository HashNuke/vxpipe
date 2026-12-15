defmodule Vxpipe.Gateway.Telephony.SIP.Output do
  @moduledoc false
  alias Vxpipe.Providers.Twilio.AudioOutputPipeline
  alias Vxpipe.Gateway.Telephony.SIP.MediaSink

  def start_link(options),
    do: AudioOutputPipeline.start_link(Keyword.put(options, :sink_module, MediaSink))

  defdelegate push(id, frame), to: AudioOutputPipeline
end
