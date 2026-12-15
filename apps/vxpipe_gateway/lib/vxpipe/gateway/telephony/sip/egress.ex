defmodule Vxpipe.Gateway.Telephony.SIP.Egress do
  @moduledoc false
  alias Vxpipe.Providers.Twilio.AudioEgressPipeline
  alias Vxpipe.Gateway.Telephony.SIP.MediaSink

  def start_link(options),
    do: AudioEgressPipeline.start_link(Keyword.put(options, :sink_module, MediaSink))

  defdelegate push(id, frame), to: AudioEgressPipeline
end
