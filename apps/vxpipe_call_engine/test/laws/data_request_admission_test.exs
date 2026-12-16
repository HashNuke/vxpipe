defmodule Vxpipe.CallEngine.DataRequest.AdmissionLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.AgentRuntime.Coordinator.OutputSettlement
  @moduletag :laws

  # Under host settlement, admitted platform input and its host output slot
  # share one correlation and open in a single Session callback.
  laws "only confirmed non-admission can skip platform output settlement" do
    law(stopped_before_admission(), expects: not OutputSettlement.await_platform?({:ok, false}))
    law(admitted(), expects: OutputSettlement.await_platform?({:ok, true}))
    law(uncertain(), expects: OutputSettlement.await_platform?({:error, :busy}))
  end
end
