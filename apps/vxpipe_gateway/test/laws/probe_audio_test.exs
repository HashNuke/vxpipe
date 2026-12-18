defmodule Vxpipe.Gateway.ProbeAudioLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Gateway.Media.STSInput
  alias Vxpipe.Gateway.Telephony.SIP.ProbeAudio
  @moduletag :laws

  # STSInput.push returns :disabled only when no native converter ran.
  laws "the recognition tap cannot duplicate native normalization" do
    law(recognition_only(), expects: STSInput.capture_recognition_normalization?(:disabled))
    law(dual(), expects: STSInput.capture_recognition_normalization?(:ok) === false)

    law(backpressured(),
      expects: STSInput.capture_recognition_normalization?({:error, :queue_full}) === false
    )
  end

  # Authentication and packet validation precede the observation. The socket
  # owner compares its current source with the epoch stamped before jitter.
  laws "a SIP capture cannot cross a hold or replay a stale epoch" do
    law(current(), expects: ProbeAudio.eligible?(false, true))
    law(held(), expects: ProbeAudio.eligible?(true, true) === false)
    law(stale(), expects: ProbeAudio.eligible?(false, false) === false)
  end
end
