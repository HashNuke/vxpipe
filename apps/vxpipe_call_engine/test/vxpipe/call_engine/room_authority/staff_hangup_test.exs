defmodule Vxpipe.CallEngine.RoomAuthority.StaffHangupTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.RoomAuthority.{EndCall, State}

  test "only the accepted leg may end the last staff conversation outside a handoff" do
    owner = self()

    state =
      struct(State,
        participant_transfer_runtime: %{
          plan: %{entry_caller: "caller", participants: %{"caller" => %{participant_id: "c"}}}
        },
        accepted_staff: %{participant_id: "s", outbound_leg: %{owner: owner}},
        participant_ids: MapSet.new(["c", "s", "old"]),
        committed_departures: MapSet.new(["old"])
      )

    assert {:noreply, ^state} = EndCall.staff_hangup(owner, "old", state)
    assert {:noreply, ^state} = EndCall.staff_hangup(nil, "s", state)

    pending = %{state | pending_participant_transfer: :pending}
    assert {:noreply, waiting} = EndCall.staff_hangup(owner, "s", pending)
    assert waiting.accepted_staff[:hung_up?] == true

    restored = EndCall.resume_staff(%{waiting | pending_participant_transfer: nil})
    assert_received {:vxpipe_staff_hangup, ^owner, "s"}
    assert {:stop, {:shutdown, :remote_hangup}, _} = EndCall.staff_hangup(owner, "s", restored)
    replaced = %{restored | accepted_staff: nil}
    assert {:noreply, ^replaced} = EndCall.staff_hangup(owner, "s", replaced)

    keep = %{state | committed_departures: MapSet.new()}
    assert {:noreply, kept} = EndCall.staff_hangup(owner, "s", keep)
    assert kept.accepted_staff.hung_up?
  end
end
