defmodule Vxpipe.CallEngine.EntryHandlerTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws

  # Inputs are normalized connection intents of human participants.
  alias Vxpipe.CallEngine.Flow.Direction
  alias Vxpipe.CallEngine.Flow.PhoneHandler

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
end
