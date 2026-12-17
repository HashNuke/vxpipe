# The receiver checks the request ID before displaying the status. These laws
# model the documented Gateway receipt shapes, not speech or transport.
defmodule Library.ApprovalTest do
  use ExUnit.Case
  use Lynx.Case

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
