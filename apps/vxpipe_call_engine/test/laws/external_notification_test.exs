defmodule Vxpipe.CallEngine.ExternalNotificationLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.CallVariables.ExternalPatch
  @moduletag :laws
  # The HTTP adapter normalizes an explicit URL opt-in to true.
  laws "only opted-in writes queue notifications" do
    law(silent(), expects: ExternalPatch.notification(false) == :not_requested)
    law(absent(), expects: ExternalPatch.notification(nil) == :not_requested)
    law(requested(), expects: ExternalPatch.notification(true) == :pending)
  end
end
