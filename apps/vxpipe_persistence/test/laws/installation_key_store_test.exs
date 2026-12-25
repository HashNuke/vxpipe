defmodule Vxpipe.Persistence.InstallationKeyStoreLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Persistence.InstallationKeyStore
  @moduletag :laws

  # PostgreSQL provides the lock. The transaction tests check inventory and fencing.
  laws "only a fresh, still empty installation can create a ring" do
    law(populated(empty),
      expects:
        InstallationKeyStore.initialization(false, empty) === {:error, :uninitialized_keyring}
    )

    law(changed(),
      expects:
        InstallationKeyStore.initialization(true, false) === {:error, :uninitialized_keyring}
    )

    law(fresh(), expects: InstallationKeyStore.initialization(true, true) === :ok)
  end

  laws "a stale rotation cannot replace the active writer" do
    law(stale(full),
      expects: InstallationKeyStore.rotation(false, full) === {:error, :stale_key_id}
    )

    law(full(), expects: InstallationKeyStore.rotation(true, true) === {:error, :keyring_full})
    law(valid(), expects: InstallationKeyStore.rotation(true, false) === :ok)
  end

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
