defmodule Vxpipe.Console.IncomingConnectionSelectionTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws

  # A direct choice is a complete connection. A carrier needs a confirmed number.
  # The React tests cover dialog cancellation, assignment and reopening.
  def commit?(carrier, assigned), do: not carrier or assigned

  laws "only a complete incoming connection replaces the previous selection" do
    law(direct(), expects: commit?(false, false))
    law(unconfirmed(), expects: not commit?(true, false))
    law(confirmed(), expects: commit?(true, true))
  end

  # Model a fresh carrier transfer with no explicit number already chosen.
  # React tests cover SIP service keys, inventory and destination editing.
  def reuse_incoming?(same_service, has_number), do: same_service and has_number

  laws "a transfer defaults to the flow number only on its own service" do
    law(same(), expects: reuse_incoming?(true, true))
    law(other(), expects: not reuse_incoming?(false, true))
    law(no_number(), expects: not reuse_incoming?(true, false))
  end
end
