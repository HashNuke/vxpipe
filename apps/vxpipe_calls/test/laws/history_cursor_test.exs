defmodule Vxpipe.Calls.HistoryCursorLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Calls.HistoryCursor
  @moduletag :laws

  # Equal UTC instants. A snapshot has no fact sequence. A fact can carry
  # variable context but must still use its persisted fact sequence.
  laws "facts precede snapshots and both use their own position before opaque ids" do
    law(baseline(), expects: HistoryCursor.position(nil, 0) == {1, 0})
    law(response(), expects: HistoryCursor.position(nil, 1) == {1, 1})
    law(edit(), expects: HistoryCursor.position(nil, 2) == {1, 2})
    law(fact(revision), expects: HistoryCursor.position(4, revision) == {0, 4})
  end
end
