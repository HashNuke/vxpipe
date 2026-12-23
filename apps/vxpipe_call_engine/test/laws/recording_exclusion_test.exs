defmodule Vxpipe.CallEngine.RecordingExclusionTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws
  alias Vxpipe.CallEngine.RoomMixer.Policy

  laws "only revocation can exclude previously buffered egress" do
    law(initial(next), expects: not Policy.excluded?(nil, next))

    law(denial(),
      expects:
        Policy.excluded?(%{effective: %{record_audio: true}}, %{effective: %{record_audio: false}})
    )

    law(allowed(),
      expects:
        not Policy.excluded?(%{effective: %{record_audio: true}}, %{
          effective: %{record_audio: true}
        })
    )
  end
end
