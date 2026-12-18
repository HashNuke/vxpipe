defmodule Vxpipe.Persistence.OAuthGrantLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Persistence.OAuth.Store

  @moduletag :laws
  # Authority.grant verifies expiry, revocation and role state in a transaction.
  # The worker must also hold the identity originally delegated by the grant.
  laws "a background grant belongs to one active user" do
    law(valid(), expects: Store.current_owner?(true, true))
    law(revoked(), expects: not Store.current_owner?(false, true))
    law(other(), expects: not Store.current_owner?(true, false))
  end
end
