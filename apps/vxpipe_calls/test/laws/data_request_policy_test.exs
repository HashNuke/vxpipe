defmodule Vxpipe.Calls.DataRequestPolicyLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Calls.{DataRequestPolicy, EditorToolCatalog}
  @moduletag :laws

  # An empty destination inventory still means the operator can configure one.
  laws "only a configured destination store enables the editor action" do
    law(no_store(), expects: not EditorToolCatalog.available?("data_request", false))
    law(ready(), expects: EditorToolCatalog.available?("data_request", true))
    law(unchanged(), expects: EditorToolCatalog.available?("hangup", false))
  end

  # The flow parser supplies a boolean. Destination checks have separate integration tests.
  laws "operator approval precedes export" do
    law(no_consent(), expects: not DataRequestPolicy.approved?(false))
    law(no_implicit_consent(), expects: not DataRequestPolicy.approved?(nil))
    law(approved(), expects: DataRequestPolicy.approved?(true))
  end
end
