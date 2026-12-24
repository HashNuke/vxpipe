defmodule Vxpipe.CallEngine.IdleDeadlineTest do
  use ExUnit.Case, async: false
  use Lynx.Case

  alias Vxpipe.CallEngine.Tool.Idle.Request
  @moduletag :laws

  # Model the sum of the three execution phases. Runtime tests observe the timer
  # actually armed by the room, including any elapsed admission time.
  laws "idle execution reserves acknowledgment, quiet time and settlement" do
    law(arming(), expects: Request.arming_timeout_ms() == 30_000)
    law(settlement(), expects: Request.settlement_grace_ms() == 5_000)

    law(silent_acknowledgment(),
      expects: Request.arming_timeout_ms() + 10_000 + Request.settlement_grace_ms() == 45_000
    )
  end
end
