defmodule Vxpipe.CallEngine.DataRequest.PlanLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.DataRequest.Plan
  @moduletag :laws
  # Publication lookup supplies an integer version distinct from the draft revision.
  laws "only published revisions have authority" do
    law(unpublished(), expects: not Plan.positive?(0))
    law(unknown(), expects: not Plan.positive?(nil))
    law(first(), expects: Plan.positive?(1))
  end
end
