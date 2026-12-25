defmodule Vxpipe.Persistence.SIPReencryptionLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Persistence.SIPReencryption
  @moduletag :laws

  # PostgreSQL applies LIMIT and skips locked records. Check every possible
  # first result count at each valid batch size, including zero and full.
  @bounded Enum.all?(1..500, fn limit ->
             Enum.all?(0..limit, fn count ->
               remaining = SIPReencryption.remaining(limit, count)
               remaining >= 0 and count + remaining == limit
             end)
           end)
  laws "SIP stores share one operator limit" do
    law(bounded(), expects: @bounded === true)
  end
end
