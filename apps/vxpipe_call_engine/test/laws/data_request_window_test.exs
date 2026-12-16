defmodule Vxpipe.CallEngine.DataRequest.WindowLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.DataRequest.Window
  @moduletag :laws

  # The writer checks attempt identity, ownership and the waiting flag first.
  # The second input is true only strictly before the monotonic deadline.
  laws "a delayed transport failure cannot bypass the retry boundary" do
    law(no_replay(reason), expects: Window.open?(:timeout, reason) == false)
    law(silent(), expects: Window.open?(:withdrawn, :timeout) == true)
    law(worker(), expects: Window.open?(:withdrawn, :delivery_failed) == false)
    law(early(), expects: Window.result(:timeout, true) == :early)
    law(failed(), expects: Window.result(:delivery_failed, true) == :delivery_failed)
    law(due(), expects: Window.result(:timeout, false) == :timeout)
    law(late(), expects: Window.result(:delivery_failed, false) == :timeout)
  end
end
