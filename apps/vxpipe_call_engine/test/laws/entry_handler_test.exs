defmodule Vxpipe.CallEngine.EntryHandlerTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws

  # Inputs are normalized connection intents of human participants.
  alias Vxpipe.CallEngine.Flow.Direction

  laws "only a direct receiving human can answer an incoming call" do
    law(direct(), expects: Direction.direct?(:receive, :start_call))
    law(transfer(), expects: not Direction.direct?(:receive, :transfer))
    law(dial(admission), expects: not Direction.direct?(:dial, admission))
  end
end
