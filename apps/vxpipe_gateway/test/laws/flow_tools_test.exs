defmodule Vxpipe.Gateway.MCP.FlowToolsLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Vxpipe.Gateway.MCP.FlowTools

  @moduletag :laws
  # The JSON schema checks identifier and revision types before this decision.
  laws "validation binds edits to a specific saved revision" do
    law(create(), expects: FlowTools.valid_target?(false, false))
    law(edit(), expects: FlowTools.valid_target?(true, true))
    law(missing_base(), expects: not FlowTools.valid_target?(true, false))
    law(missing_id(), expects: not FlowTools.valid_target?(false, true))
  end
end
