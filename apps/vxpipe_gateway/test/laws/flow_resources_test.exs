defmodule Vxpipe.Gateway.MCP.FlowResourcesLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Vxpipe.Gateway.MCP.FlowResources

  @moduletag :laws
  # URI parsing and exact HTTPS scheme checks run before this disclosure decision.
  laws "authoring lookups omit URL credentials, parameters and fragments" do
    law(valid(), expects: FlowResources.publishable?(true, true, true, true))
    law(no_host(), expects: not FlowResources.publishable?(false, true, true, true))
    law(credentials(), expects: not FlowResources.publishable?(true, false, true, true))
    law(query(), expects: not FlowResources.publishable?(true, true, false, true))
    law(fragment(), expects: not FlowResources.publishable?(true, true, true, false))
  end
end
