defmodule Vxpipe.Calls.VariableActivityLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Calls.VariableActivity
  @moduletag :laws

  laws "a reset is not another response even though both belong to the same request" do
    law(clear(), expects: VariableActivity.action(:data_request, nil) == :cleared)
    law(reject(), expects: VariableActivity.action(:data_request, false) == :response)
    law(silent(), expects: VariableActivity.action(:api, nil) == :api)
  end

  # The presenter compares both changed paths and the touched sections
  # because a decision field may be unchanged in a successful response.
  laws "a hidden decision must not be inferred from its verdict" do
    law(partial_accept(), expects: VariableActivity.outcome(false, true) == nil)
    law(partial_reject(), expects: VariableActivity.outcome(false, false) == nil)
    law(visible_reject(), expects: VariableActivity.outcome(true, false) == false)
    law(visible_accept(), expects: VariableActivity.outcome(true, true) == true)
    law(no_decision(), expects: VariableActivity.outcome(true, nil) == nil)
  end

  # Only declared sections reach this check. An original no-op retains
  # its provenance, a fully filtered set of changed paths does not.
  laws "hidden participant writes cannot leave a target in the timeline" do
    law(filtered(), expects: not VariableActivity.attributable?([[:secret]], [], false))
    law(kept(), expects: VariableActivity.attributable?([[:id], [:secret]], [[:id]], false))
    law(unchanged(), expects: VariableActivity.attributable?([], [], true))
    law(legacy(), expects: VariableActivity.attributable?(nil, nil, true))
    law(partial_legacy(), expects: not VariableActivity.attributable?(nil, nil, false))
  end
end
