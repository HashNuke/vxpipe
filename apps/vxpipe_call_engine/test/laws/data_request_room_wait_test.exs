defmodule Vxpipe.CallEngine.DataRequest.RoomWaitLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.RoomAuthority.DataWait
  @moduletag :laws

  # Timers may be armed more than once for long windows. Only the writer
  # may decide a timeout, strictly against the original monotonic deadline.
  laws "a room timer cannot silently extend the original window" do
    law(other_wait(), expects: DataWait.restore?(false, true, true) == false)
    law(retired(), expects: DataWait.restore?(true, false, true) == false)
    law(transfer(), expects: DataWait.restore?(true, true, false) == false)
    law(silent_edit(), expects: DataWait.restore?(true, true, true) == true)
    law(expired(), expects: DataWait.delay(-1) == 0)
    law(due(), expects: DataWait.delay(0) == 0)
    law(normal(), expects: DataWait.delay(120_000) == 120_000)
    law(long(), expects: DataWait.delay(4_294_967_296) == 4_294_967_295)
  end
end
