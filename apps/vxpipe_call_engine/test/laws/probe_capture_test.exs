defmodule Vxpipe.CallEngine.ProbeCaptureLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.Diagnostics.ProbePort
  @moduletag :laws

  # Inputs model the pending count and proposed byte total. The runtime
  # contention and stalled-worker tests cover atomic reservation and release.
  laws "bounded handoff reserves before copying" do
    law(last_frame(), expects: ProbePort.fits?(63, 262_144))
    law(overflow(), expects: ProbePort.fits?(64, 0) === false)
    law(bytes(), expects: ProbePort.fits?(1, 262_145) === false)
  end

  # The committed interval identifies exactly one active sender.
  laws "only attributable direct conversation replies qualify" do
    law(eligible(), expects: ProbePort.output_allowed?("a", "a", :conversation, :participant))

    law(private_output(),
      expects: ProbePort.output_allowed?("a", "a", :private, :participant) === false
    )

    law(mixed(), expects: ProbePort.output_allowed?("a", "a", :mixed, :participant) === false)
    law(room(), expects: ProbePort.output_allowed?("a", "a", :conversation, :room) === false)

    law(stale(),
      expects: ProbePort.output_allowed?("a", "b", :conversation, :participant) === false
    )
  end
end
