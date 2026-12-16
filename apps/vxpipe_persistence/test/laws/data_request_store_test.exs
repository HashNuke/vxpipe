defmodule Vxpipe.Persistence.DataRequestStoreLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Persistence.DataRequestStore
  @moduletag :laws
  # The row lock orders writes. The adapter checks digest and exact identity
  # before reconciling distinct receipts with the same request ID.
  laws "a delayed write cannot overwrite a recorded delivery outcome" do
    law(delayed(), expects: DataRequestStore.reconcile_delivery(true, true, false) == :keep)
    law(racing(), expects: DataRequestStore.reconcile_delivery(true, true, true) == :conflict)
    law(changed(), expects: DataRequestStore.reconcile_delivery(false, false, true) == :conflict)
    law(ack(), expects: DataRequestStore.reconcile_delivery(true, false, true) == :save)
  end
end
