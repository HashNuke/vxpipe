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
end
