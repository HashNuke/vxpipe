defmodule Vxpipe.CallEngine.ProbeCaptureLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.Diagnostics.{ProbeEvidence, ProbePort}
  @moduletag :laws

  # Inputs model the pending count and proposed byte total. The runtime
  # contention and stalled-worker tests cover atomic reservation and release.
  laws "bounded handoff reserves before copying" do
    law(last_frame(), expects: ProbePort.fits?(63, 262_144))
    law(overflow(), expects: ProbePort.fits?(64, 0) === false)
    law(bytes(), expects: ProbePort.fits?(1, 262_145) === false)
  end

  # One 20ms frame advances 960 RTP ticks on WebRTC, 160 on SIP.
  # The same duration on a SIP 16kHz speech branch advances 40 scaled ms ticks.
  laws "packet timing preserves the source clock through conversion" do
    law(web_egress(),
      expects: ProbePort.timing(:webrtc, :egress_pcm, 16000, 960) === {48000, 960}
    )

    law(web_input(),
      expects: ProbePort.timing(:webrtc, :stt_accepted, 16000, 320) === {16000, 320}
    )

    law(g722_inbound(), expects: ProbePort.timing(:sip, :caller_rtp, 16000, 160) === {8000, 160})
    law(g722_outbound(), expects: ProbePort.timing(:sip, :egress_rtp, 16000, 320) === {8000, 320})
    law(pbx_egress(), expects: ProbePort.timing(:sip, :egress_pcm, 48000, 160) === {8000, 160})
    law(pbx_input(), expects: ProbePort.timing(:sip, :native_accepted, 16000, 40) === {2000, 40})

    law(fractional_clock(),
      expects: ProbePort.timing(:sip, :normalized_input, 44100, 111) === {1000, 20}
    )

    law(no_timestamp(),
      expects: ProbePort.timing(:sip, :provider_reply, 24000, nil) === {24000, nil}
    )
  end

  # Every withheld or dropped frame creates a local discontinuity. The
  # runtime tests exercise the atomic counters and room token exchange.
  laws "a gate or observer gap cannot claim continuous coverage" do
    law(unseen(), expects: ProbeEvidence.coverage(0, 0, true, 1) === "unavailable")
    law(denied(), expects: ProbeEvidence.coverage(2, 0, false, 1) === "withheld")
    law(gap(), expects: ProbeEvidence.coverage(2, 2, true, 1) === "partial")
    law(expired(), expects: ProbeEvidence.coverage(2, 1, true, 0) === "partial")
    law(intact(), expects: ProbeEvidence.coverage(2, 2, true, 0) === "observed")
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
