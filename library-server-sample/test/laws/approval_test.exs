# The receiver checks the request ID before displaying the status. These laws
# model the documented Gateway receipt shapes, not speech or transport.
defmodule Library.ApprovalTest do
  use ExUnit.Case
  use Lynx.Case

  # Treat SDK verification of the signed body, timestamp and configured
  # endpoint as one result. Python tests separately exercise the wire format.
  laws "only verified deliveries with a callback token can open an approval" do
    law(unsigned(), expects: not Library.Model.open?(true, false))
    law(incomplete(), expects: not Library.Model.open?(false, true))
    law(missing(), expects: not Library.Model.open?(false, false))
    law(ready(), expects: Library.Model.open?(true, true))
  end

  laws "library approval" do
    law(rejection_and_uncertainty(),
      expects:
        {Library.Model.message(410, :missing), Library.Model.message(503, :missing),
         Library.Model.message(200, :missing)} === {:failed, :failed, :failed}
    )

    law(requester_must_still_be_present(),
      expects:
        {Library.Model.message(200, :participant_unavailable),
         Library.Model.message(200, :queued), Library.Model.message(202, :committed),
         Library.Model.message(200, :superseded)} === {:failed, :updated, :pending, :withdrawn}
    )
  end
end
