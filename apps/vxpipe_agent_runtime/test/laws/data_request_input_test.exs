defmodule Vxpipe.AgentRuntime.DataRequestInputLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.AgentRuntime.DataRequestInput
  @moduletag :laws
  # The host provides the outcome and the budget from the serialized room ledger.
  laws "only a timeout with a remaining attempt may invite a retry" do
    law(rejected(), expects: not DataRequestInput.eligibility?(false, true, true))
    law(exhausted(), expects: not DataRequestInput.eligibility?(true, false, true))
    law(malformed(), expects: not DataRequestInput.eligibility?(true, true, nil))
    law(permitted(), expects: DataRequestInput.eligibility?(true, true, true))
    law(fallback(), expects: DataRequestInput.eligibility?(true, true, false))
  end
end
