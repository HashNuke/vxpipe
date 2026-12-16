defmodule Vxpipe.CallEngine.DataRequest.NotificationLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.DataRequest.Notifications
  @moduletag :laws

  # Projection operates on the bound participant's section grants, independently
  # of the authenticated destination's wider write scope.
  laws "only a readable section may enter a participant continuation" do
    law(hidden(), expects: not Notifications.readable?(nil))
    law(write_only(), expects: not Notifications.readable?(:write))
    law(readable(), expects: Notifications.readable?(:read))
    law(shared(), expects: Notifications.readable?(:read_write))
  end
end
