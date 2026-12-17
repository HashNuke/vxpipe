defmodule Vxpipe.Gateway.ProbeGrantLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Gateway.Probe.Evidence
  alias Vxpipe.Gateway.Probe.Grant
  @moduletag :laws

  # Participant and source belong to the approved caller or agents. Any
  # supplied leg must match the granted listener. Runtime tests cover lookup
  # of the pinned IDs and media withdrawal during repository reads.
  laws "a dialogue event cannot cross a staff handoff" do
    law(caller_agent(), expects: Evidence.dialogue?(true, true, true))
    law(private_speaker(), expects: not Evidence.dialogue?(false, true, true))
    law(private_source(), expects: not Evidence.dialogue?(true, false, true))
    law(other_leg(), expects: not Evidence.dialogue?(true, true, false))
  end

  # Inputs are verified credential, binding and expiry comparisons from one run.
  # ExUnit covers actual digest checks, database state, clocks and cleanup.
  laws "probe grants never outlive authorization or exact binding" do
    law(valid(), expects: Grant.allowed?(true, true, true, true))
    law(foreign_subject(), expects: not Grant.allowed?(false, true, true, true))
    law(wrong_grant(), expects: not Grant.allowed?(true, false, true, true))
    law(expired(), expects: not Grant.allowed?(true, true, false, true))
    law(revoked(), expects: not Grant.allowed?(true, true, true, false))
    law(dead_lease(), expects: Grant.expired?(100, 100, 150))
    law(absolute_expiry(), expects: Grant.expired?(150, 200, 150))
    law(bounded_lease(), expects: not Grant.expired?(1, 2, 3))
  end
end
