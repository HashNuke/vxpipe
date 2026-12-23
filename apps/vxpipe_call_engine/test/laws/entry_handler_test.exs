defmodule Vxpipe.CallEngine.EntryHandlerTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws

  # Inputs are normalized connection intents of human participants.
  alias Vxpipe.CallEngine.Flow.Direction
  alias Vxpipe.CallEngine.Flow.PhoneHandler
  alias Vxpipe.CallEngine.RoomAuthority.EntryBackup

  laws "backup requires proof for this attempt" do
    law(no_dial(), expects: EntryBackup.settled?({:not_submitted, 1}, 1))
    law(unknown(), expects: not EntryBackup.settled?({:unknown, 1}, 1))
    law(previous(), expects: not EntryBackup.settled?({:released, 1}, 2))
  end

  laws "only a current released primary can trigger the alternate" do
    law(released(), expects: EntryBackup.can_retry?(true, true, true, false))
    law(uncertain(), expects: not EntryBackup.can_retry?(true, false, true, false))
    law(stale(), expects: not EntryBackup.can_retry?(true, true, false, false))
    law(terminal(), expects: not EntryBackup.can_retry?(true, true, true, true))
    law(chain(), expects: not EntryBackup.can_retry?(false, true, true, false))
  end

  laws "automatic staff dialing requires a fixed transfer destination" do
    law(staff(), expects: PhoneHandler.eligible?(:dial, :transfer, true))
    law(dynamic(), expects: not PhoneHandler.eligible?(:dial, :transfer, false))
    law(callee(), expects: not PhoneHandler.eligible?(:dial, :start_call, true))
    law(receiver(), expects: not PhoneHandler.eligible?(:receive, :transfer, true))
  end

  laws "unmarked human handlers must receive directly" do
    law(direct(), expects: Direction.direct?(:receive, :start_call))
    law(transfer(), expects: not Direction.direct?(:receive, :transfer))
    law(dial(admission), expects: not Direction.direct?(:dial, admission))
  end

  laws "distinguish confirmed staff outcomes" do
    law(connection(),
      expects: EntryBackup.failure(:connection_failed) == :staff_connection_failed
    )

    law(declined(), expects: EntryBackup.failure(:rejected) == :staff_rejected)
    law(unanswered(), expects: EntryBackup.failure(:no_answer) == :staff_unanswered)
  end
end
