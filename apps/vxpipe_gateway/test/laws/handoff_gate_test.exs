defmodule Vxpipe.Gateway.Media.HandoffGateLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Vxpipe.Gateway.Media.HandoffGate
  @moduletag :laws

  # Each integer models an exact authority, Entry activation and correlation tuple.
  laws "only the next generation of the same Entry can take a primary hold" do
    law(backup(), expects: HandoffGate.successor?(1, 1, 1, 2))
    law(other_entry(), expects: not HandoffGate.successor?(1, 2, 1, 2))
    law(ordinary(), expects: not HandoffGate.successor?(nil, nil, 1, 2))
    law(replayed(), expects: not HandoffGate.successor?(1, 1, 2, 2))
    law(stale(), expects: not HandoffGate.successor?(1, 1, 2, 1))
  end
end
