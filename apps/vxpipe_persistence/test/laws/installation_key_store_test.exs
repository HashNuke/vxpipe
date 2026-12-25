defmodule Vxpipe.Persistence.InstallationKeyStoreLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Persistence.InstallationKeyStore
  @moduletag :laws

  # PostgreSQL provides the lock. The transaction tests check inventory and fencing.
  laws "only known idle decrypt keys can be retired" do
    law(active(known, used),
      expects: InstallationKeyStore.retirement(true, known, used) === {:error, :active_key}
    )

    law(missing(used),
      expects: InstallationKeyStore.retirement(false, false, used) === {:error, :unknown_key}
    )

    law(referenced(),
      expects: InstallationKeyStore.retirement(false, true, true) === {:error, :key_in_use}
    )

    law(idle(), expects: InstallationKeyStore.retirement(false, true, false) === :ok)
  end
end
