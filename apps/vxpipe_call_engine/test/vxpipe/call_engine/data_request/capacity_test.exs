defmodule Vxpipe.CallEngine.DataRequest.CapacityTest do
  use ExUnit.Case, async: true
  import Vxpipe.CallEngine.DataRequestFixture
  alias Vxpipe.CallEngine.CallVariables

  test "a full ordinary receipt ledger cannot strand an admitted callback or evict prior keys" do
    {writer, context, pin} = data_room(second: true)
    {:dispatch, attempt} = CallVariables.request_data(writer, context)
    other = %{context | agent_participant_id: "part_second", activation_id: "act_second"}
    {:dispatch, absent} = CallVariables.request_data(writer, other)
    principal = callback(attempt, pin)
    machine = Map.merge(principal, %{source: :api, principal_id: "sync", outputs: pin.fields})
    edit = %{"intake" => %{"note" => "received"}}

    for revision <- 1..512 do
      assert {:ok, %{global_revision: ^revision}} =
               CallVariables.patch(writer, machine, Integer.to_string(revision), edit)
    end

    assert {:error, :overloaded} = CallVariables.patch(writer, machine, "513", edit)
    changed = %{"intake" => %{"note" => "different"}}
    assert {:error, :conflict} = CallVariables.patch(writer, machine, "1", changed)

    missing = %{callback(absent, pin) | recipients: %{}}
    negative = %{"customer" => %{"verified" => false}}

    assert {:ok, %{failure_reason: :participant_unavailable} = failure} =
             CallVariables.patch(writer, missing, absent.id, negative)

    assert {:ok, ^failure} = CallVariables.patch(writer, missing, absent.id, negative)

    values = %{"customer" => %{"found" => false}}

    assert {:ok, %{global_revision: 513} = result} =
             CallVariables.patch(writer, principal, attempt.id, values)

    assert {:ok, ^result} = CallVariables.patch(writer, principal, attempt.id, values)
    assert {:ok, %{global_revision: 1}} = CallVariables.patch(writer, machine, "1", edit)
    assert {:error, :overloaded} = CallVariables.patch(writer, machine, "513", edit)
  end
end
