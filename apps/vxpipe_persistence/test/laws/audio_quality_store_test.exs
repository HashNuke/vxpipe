defmodule Vxpipe.Persistence.AudioQualityStoreLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Persistence.AudioQualityStore
  @moduletag :laws

  # The tenant-scoped call row and unique index supply the outer identity.
  # JSON encoding and SQL conflict handling are exercised in AudioQualityStoreTest.
  laws "the stream key distinguishes observations within a call" do
    law(remote(),
      expects:
        AudioQualityStore.identity(%{
          participant_id: "p",
          leg_id: "l",
          stream_epoch: "e",
          direction: "outbound",
          observation: "remote"
        }) ===
          ["p", "l", "e", "outbound", "remote"]
    )

    law(playout(),
      expects:
        AudioQualityStore.identity(%{
          participant_id: "p",
          leg_id: "l",
          stream_epoch: "e",
          direction: "outbound",
          observation: "local"
        }) ===
          ["p", "l", "e", "outbound", "local"]
    )
  end
end
