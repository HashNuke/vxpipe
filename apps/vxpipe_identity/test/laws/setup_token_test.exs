defmodule Vxpipe.Identity.SetupTokenLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  @moduletag :laws

  # No persistence or password hashing should be reached for a missing token.
  @deps %{setup_token_digest: :crypto.hash(:sha256, "fixture"), installations: nil, hasher: nil}
  @blocked Vxpipe.Identity.Bootstrap.complete_first_run(@deps, "owner@example.test", "abc", "abc") ==
             {:error, :proof_required}

  laws "protected first run" do
    law(unconfigured_production(),
      expects: Vxpipe.Identity.Bootstrap.first_run_status(:missing) === {:error, :unavailable}
    )

    law(local(),
      expects: Vxpipe.Identity.Bootstrap.first_run_status(nil) === {:ok, :pending_first_run}
    )

    law(missing_token_denied_before_hashing(), expects: @blocked == true)
  end
end
