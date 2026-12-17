defmodule Vxpipe.CallEngine.RoomPatchLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.RoomAuthority.{ParticipantLifecycle, VariableUpdates}
  @moduletag :laws
  # The room compares the authenticated incarnation to its immutable identity.
  laws "external commands cannot migrate between incarnations" do
    law(stale(ready), expects: VariableUpdates.admission(false, ready) == {:error, :expired})
    law(preparing(), expects: VariableUpdates.admission(true, false) == {:error, :unavailable})
    law(current(), expects: VariableUpdates.admission(true, true) == :ok)
  end

  # The room selects a pinned activation before testing its roster membership.
  # Transport availability is a separate input to VariableEvents.route/3.
  laws "only a present agent without a committed departure owns data requests" do
    law(present(), expects: VariableUpdates.admitted?(:agent, true, false))
    law(removed(), expects: not VariableUpdates.admitted?(:agent, false, false))
    law(departed(), expects: not VariableUpdates.admitted?(:agent, true, true))
    law(reassigned(), expects: not VariableUpdates.admitted?(:human, true, false))
  end

  laws "a generic admission cannot recover the retired participant's activation" do
    law(retired(),
      expects: ParticipantLifecycle.retire_binding(%{participant_id: :old}, :old) == nil
    )

    law(retained(),
      expects:
        ParticipantLifecycle.retire_binding(%{participant_id: :next}, :old) == %{
          participant_id: :next
        }
    )
  end
end
