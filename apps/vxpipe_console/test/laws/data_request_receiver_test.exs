defmodule Vxpipe.Console.DataRequestReceiverLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Examples.DataRequestReceiver
  @moduletag :laws

  # Scope the store to one destination, and verify signature, tenant,
  # freshness, body ID and expiry before reserving by ID.
  laws "only a new delivery or retry of the original bytes can post a callback" do
    law(first(), expects: DataRequestReceiver.admit(nil, :a) == :send)
    law(inflight(), expects: DataRequestReceiver.admit({:a, :sending, 1}, :a) == :busy)
    law(uncertain(), expects: DataRequestReceiver.admit({:a, :retry, 1}, :a) == :send)
    law(done(), expects: DataRequestReceiver.admit({:a, :done, 1}, :a) == :replay)
    law(changed(), expects: DataRequestReceiver.admit({:a, :retry, 1}, :b) == :conflict)
  end
end
