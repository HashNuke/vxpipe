defmodule Vxpipe.CallEngine.DataRequest.NotificationLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.DataRequest.{Notifications, ReceiptRecorder}
  @moduletag :laws

  # Projection operates on the bound participant's section grants, independently
  # of the authenticated destination's wider write scope.
  laws "only a readable section may enter a participant continuation" do
    law(hidden(), expects: not Notifications.readable?(nil))
    law(write_only(), expects: not Notifications.readable?(:write))
    law(readable(), expects: Notifications.readable?(:read))
    law(shared(), expects: Notifications.readable?(:read_write))
  end

  # Both casts originate at the variable writer. This models the receipt
  # retained after each ordered cast, with writer loss observed via its monitor.
  laws "writer loss withdraws only a pending delivery and preserves existing timestamps" do
    law(waiting(), expects: ReceiptRecorder.transition(false, false, :live) == :watch)
    law(shutdown(), expects: ReceiptRecorder.transition(false, false, :lost) == :withdraw)
    law(queued(status), expects: ReceiptRecorder.transition(true, false, status) == :record)
    law(withdrawn(status), expects: ReceiptRecorder.transition(false, true, status) == :record)
  end
end
