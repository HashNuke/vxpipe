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

  # At least one submitted section is visible. Compare the presence of
  # changes before and after projection, including multi-section no-ops.
  laws "an unchanged section cannot expose a hidden change" do
    law(hidden_edit(), expects: not VariableActivity.visible_write?(true, false))
    law(visible_edit(), expects: VariableActivity.visible_write?(true, true))
    law(receipt(), expects: VariableActivity.visible_write?(false, false))
  end

  # The application compares both raw and visible values only across
  # adjacent section or global revisions. A single array path can contain many item fields.
  laws "a hidden item edit cannot claim an array or release a verdict" do
    law(add_secret(), expects: VariableActivity.change_scope(true, false, true) == :hidden)
    law(remove_secret(), expects: VariableActivity.change_scope(true, false, false) == :hidden)
    law(mixed(), expects: VariableActivity.change_scope(true, true, false) == :partial)
    law(declared(), expects: VariableActivity.change_scope(true, true, true) == :visible)
  end
end
