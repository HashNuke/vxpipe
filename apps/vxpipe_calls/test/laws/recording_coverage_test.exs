defmodule Vxpipe.Calls.RecordingCoverageTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws
  alias Vxpipe.Calls.CallRecordingStatus

  laws "capture loss takes precedence over exclusion evidence" do
    law(loss(excluded),
      expects: CallRecordingStatus.coverage_label(true, excluded) == "incomplete"
    )

    law(excluded(), expects: CallRecordingStatus.coverage_label(false, true) == "exclusions")
    law(unproven(), expects: CallRecordingStatus.coverage_label(false, false) == nil)
  end
end
