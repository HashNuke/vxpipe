defmodule Vxpipe.CallEngine.ExternalNotificationLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.CallVariables.ExternalPatch
  @moduletag :laws
  # The authenticated endpoint chooses the origin, independently of user fields.
  laws "only a data request response schedules a conversation" do
    law(silent(), expects: ExternalPatch.notify?(:api) == false)
    law(absent(), expects: ExternalPatch.notify?(nil) == false)
    law(requested(), expects: ExternalPatch.notify?(:data_request) == true)
  end
end
