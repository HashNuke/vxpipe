defmodule Vxpipe.Calls.RecordingWarningLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Calls.Flows

  @moduletag :laws

  # Runtime tests resolve installation options from the ordinary backend.
  # Omitted values remain distinct from an explicit recording denial.
  laws "authoring follows the selected writer before legacy storage availability" do
    law(disabled(), expects: not Flows.effective_recording?(:inherit, false, true))
    law(enabled(), expects: Flows.effective_recording?(:inherit, true, true))
    law(explicit(), expects: Flows.effective_recording?(true, false, true))
    law(denied(), expects: not Flows.effective_recording?(false, true, true))
    law(legacy(), expects: Flows.effective_recording?(:inherit, :inherit, true))
    law(absent(), expects: not Flows.effective_recording?(:inherit, :inherit, false))
  end
end
