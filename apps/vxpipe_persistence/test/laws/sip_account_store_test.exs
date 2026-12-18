defmodule Vxpipe.Persistence.SIPAccountStoreLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Persistence.SIPAccountStore
  @moduletag :laws

  laws "only a replacement credential requires new registration" do
    law(rename(), expects: SIPAccountStore.next_credential_revision(7, false) === 7)
    law(rotate(), expects: SIPAccountStore.next_credential_revision(7, true) === 8)
  end

  # Login tuples include canonical host, port, registration user and auth user.
  # The runtime tests cover the encryption context and tenant row lock.
  laws "a blank edit cannot send a saved credential to a different login" do
    law(same(), expects: SIPAccountStore.edit_policy("a", "a", 1, false) === :ok)

    law(changed(),
      expects: SIPAccountStore.edit_policy("a", "b", 0, false) === {:error, :invalid_sip_account}
    )

    law(assigned(),
      expects: SIPAccountStore.edit_policy("a", "b", 1, true) === {:error, :sip_account_in_use}
    )

    law(unassigned(), expects: SIPAccountStore.edit_policy("a", "b", 0, true) === :ok)
  end
end
