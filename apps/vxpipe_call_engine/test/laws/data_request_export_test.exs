defmodule Vxpipe.CallEngine.DataRequest.ExportLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.DataRequest.Delivery
  @moduletag :laws

  # The writer checks attempt identity, pin and caller before this last
  # gate. Runtime tests cover the interval around registration and signing.
  laws "only a current and still waiting authority may export" do
    law(settled(wait, timely), expects: Delivery.open?(false, wait, timely) == false)
    law(expired(), expects: Delivery.open?(true, :waiting, false) == false)
    law(failed(), expects: Delivery.open?(true, :delivery_failed, true) == false)
    law(active(), expects: Delivery.open?(true, :waiting, true) == true)
  end
end
