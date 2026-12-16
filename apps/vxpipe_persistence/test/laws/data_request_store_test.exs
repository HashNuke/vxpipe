defmodule Vxpipe.Persistence.DataRequestStoreLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Persistence.DataRequestStore
  @moduletag :laws
  # Incoming identifiers are normalized at call admission. Do not recover
  # an identity from dialing addresses or private SIP parameters.
  laws "only the reported name and number can leave the call row" do
    law(number(), expects: DataRequestStore.reported?(:caller_id_number))
    law(name(), expects: DataRequestStore.reported?(:caller_id_name))
    law(sip(), expects: not DataRequestStore.reported?(:caller_sip_uri))
    law(raw(), expects: not DataRequestStore.reported?(:incoming_from))
    law(destination(), expects: not DataRequestStore.reported?(:to_number))
  end

  # The row lock orders writes. The adapter checks digest and exact identity
  # before reconciling distinct receipts with the same request ID.
  laws "a delayed write cannot overwrite a recorded delivery outcome" do
    law(delayed(), expects: DataRequestStore.reconcile_delivery(true, true, false) == :keep)
    law(racing(), expects: DataRequestStore.reconcile_delivery(true, true, true) == :conflict)
    law(changed(), expects: DataRequestStore.reconcile_delivery(false, false, true) == :conflict)
    law(ack(), expects: DataRequestStore.reconcile_delivery(true, false, true) == :save)
  end
end
