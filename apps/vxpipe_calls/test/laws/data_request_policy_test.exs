defmodule Vxpipe.Calls.DataRequestPolicyLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Calls.{DataRequestPolicy, EditorToolCatalog, TelephonyPlanEncoding}
  @moduletag :laws

  # The storage codec checks the exact shape and deterministic bytes.
  laws "only agent-directed retries may omit the mode in a stored plan" do
    law(legacy(), expects: TelephonyPlanEncoding.legacy_retry?(%{retry_mode: :agent}))
    law(automatic(), expects: not TelephonyPlanEncoding.legacy_retry?(%{retry_mode: :automatic}))
    law(other(), expects: not TelephonyPlanEncoding.legacy_retry?(%{retry_mode: :unknown}))
  end

  # An empty destination inventory still means the operator can configure one.
  laws "only a configured destination store enables the editor action" do
    law(no_store(), expects: not EditorToolCatalog.available?("data_request", false))
    law(ready(), expects: EditorToolCatalog.available?("data_request", true))
    law(unchanged(), expects: EditorToolCatalog.available?("hangup", false))
  end

  # Tenant and URL checks are covered separately. Older drafts can explicitly block export.
  @default_export Vxpipe.CallEngine.Flow.DataRequest.__struct__().export_approved
  laws "a configured request needs no additional checkbox" do
    law(default(), expects: DataRequestPolicy.approved?(@default_export))
    law(legacy_block(), expects: not DataRequestPolicy.approved?(false))
    law(malformed(), expects: not DataRequestPolicy.approved?(nil))
    law(approved(), expects: DataRequestPolicy.approved?(true))
  end
end
