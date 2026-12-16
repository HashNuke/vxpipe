defmodule Vxpipe.CallEngine.DataRequest.DispatchLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.DataRequest.Dispatch
  @moduletag :laws

  # The room owns a process monitor. Only a normal exit leaves the pending
  # wait unchanged. A runtime test also exercises an actual worker crash.
  laws "a failed webhook wakes the waiting agent without treating an ACK as a decision" do
    law(failed(), expects: Dispatch.exit_reason(:failed) == {:shutdown, :delivery_failed})
    law(ack(), expects: Dispatch.exit_reason(:accepted) == :normal)
    law(stale(), expects: Dispatch.exit_reason(:stopped) == :normal)
  end
end
