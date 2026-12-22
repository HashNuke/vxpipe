defmodule Vxpipe.CallEngine.TransferRecoveryCueTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws
  alias Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.HumanMediaHandoff

  laws "a refused transfer never sounds connected" do
    law(blocked(), expects: not HumanMediaHandoff.recovery_cue?(:transfer_guardrail_blocked))

    law(unavailable(),
      expects: not HumanMediaHandoff.recovery_cue?(:transfer_guardrail_unavailable)
    )

    law(returned(), expects: HumanMediaHandoff.recovery_cue?(:destination_unavailable))
  end
end
