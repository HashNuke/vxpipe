defmodule Vxpipe.Gateway.StaffRingTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws
  alias Vxpipe.Gateway.Telephony.StaffRing

  laws "a queued timeout cannot let an expired staff answer through" do
    law(at_deadline(), expects: not StaffRing.answered_in_time?(5000, 5000))
    law(early(), expects: StaffRing.answered_in_time?(4999, 5000))
    law(late(), expects: not StaffRing.answered_in_time?(5001, 5000))
  end
end
