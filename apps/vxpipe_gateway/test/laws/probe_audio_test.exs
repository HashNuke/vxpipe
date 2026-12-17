defmodule Vxpipe.Gateway.ProbeAudioLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Gateway.Telephony.SIP.ProbeAudio
  @moduletag :laws

  # Authentication and packet validation precede the observation. The socket
  # owner compares its current source with the epoch stamped before jitter.
  laws "a SIP capture cannot cross a hold or replay a stale epoch" do
    law(current(), expects: ProbeAudio.eligible?(false, true))
    law(held(), expects: ProbeAudio.eligible?(true, true) === false)
    law(stale(), expects: ProbeAudio.eligible?(false, false) === false)
  end
end
