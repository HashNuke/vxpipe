defmodule Vxpipe.Gateway.Probe.PeerLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Gateway.Probe.Peer

  @moduletag :laws
  # Owner validation and PCM bounds precede this decision. A sending turn remains
  # active through the final pacing interval unless explicitly interrupted.
  laws "a new utterance requires an acknowledged idle connection" do
    law(ready(), expects: Peer.available?(true, true))
    law(early(), expects: not Peer.available?(false, true))
    law(overlap(), expects: not Peer.available?(true, false))
  end

  # Sideband IDs must be binary. Only a matching live attempt may arm acceptance once.
  laws "staff readiness belongs to the current pending transfer" do
    law(current(), expects: Peer.arm?(true, true))
    law(stale(), expects: not Peer.arm?(false, true))
    law(replayed(), expects: not Peer.arm?(true, false))
  end

  laws "diagnostic speech is limited to thirty seconds of linear16" do
    law(limit(), expects: Vxpipe.Gateway.Probe.Speech.bounded?(960_000, 16000))
    law(excess(), expects: not Vxpipe.Gateway.Probe.Speech.bounded?(960_002, 16000))
  end
end
