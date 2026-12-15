defmodule Vxpipe.Calls.SIPLoginLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Vxpipe.Calls.TelnyxSIPLogins, as: Logins
  @moduletag :laws

  # The tenant and carrier ID are fixed by the directory lookup under the
  # write lock. SQL supplies the usage count. nil denotes an empty slot.
  laws "SIP credential changes" do
    law(new_login(), expects: Logins.writable?(1, nil, nil, false, false))
    law(rotate(), expects: Logins.writable?(1, "current", "current", true, false))
    law(reject_overwrite(), expects: not Logins.writable?(1, "current", nil, false, false))
    law(reject_recreate(), expects: not Logins.writable?(1, nil, "removed", true, false))
    law(reject_replacement(), expects: not Logins.writable?(1, "new", "old", true, false))
    law(reject_rename(), expects: not Logins.writable?(1, "same", "same", false, false))
    law(reject_duplicate(), expects: not Logins.writable?(1, nil, nil, false, true))
    law(reject_ambiguous(), expects: not Logins.writable?(2, nil, nil, false, false))
    law(reject_missing(), expects: not Logins.writable?(0, nil, nil, false, false))
    law(remove(), expects: Logins.removable?("same", "same", 0))
    law(stale(), expects: not Logins.removable?("new", "old", 0))
    law(in_use(), expects: not Logins.removable?("same", "same", 1))
  end
end
