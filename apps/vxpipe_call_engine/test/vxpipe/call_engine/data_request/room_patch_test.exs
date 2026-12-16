defmodule Vxpipe.CallEngine.DataRequest.RoomPatchTest do
  use ExUnit.Case, async: false
  alias Vxpipe.CallEngine
  alias Vxpipe.CallEngine.{CallVariables, TestVoiceToolRoom}

  setup do
    TestVoiceToolRoom.configure()

    {plan, room, caller, voice, sink} =
      TestVoiceToolRoom.start_call(
        call_variables: %{
          "crm" => %{
            schema: %{"type" => "object", "properties" => %{"name" => %{"type" => "string"}}}
          }
        },
        variable_permissions: %{"crm" => ["read"]}
      )

    auth = %{
      tenant_id: plan.tenant_id,
      call_id: plan.call_id,
      room_id: plan.room_id,
      incarnation_id: room.incarnation_id,
      source: :api,
      principal_id: "writer",
      outputs: %{"crm" => ["name"]}
    }

    %{plan: plan, room: room, auth: auth, caller: caller, voice: voice, sink: sink}
  end

  test "a command stranded in the writer mailbox cannot commit after its caller timed out", %{
    auth: auth
  } do
    alias Vxpipe.CallEngine.Command.PatchVariables
    writer = CallVariables.whereis(auth.incarnation_id)
    values = %{"crm" => %{"name" => "Private Example"}}

    expired =
      struct!(PatchVariables,
        principal: auth,
        id: "retry",
        values: values,
        deadline: System.monotonic_time(:millisecond)
      )

    refute inspect(expired) =~ "Private Example"
    assert {:error, :unavailable} = CallVariables.patch(writer, expired)

    assert {:ok, %{global_revision: 1}} =
             CallEngine.patch_variables(auth, "retry", %{"crm" => %{"name" => "Correct"}})
  end

  test "rejects other incarnations and never writes through a stopped room", %{auth: auth} do
    values = %{"crm" => %{"name" => "Example"}}

    assert {:error, :expired} =
             CallEngine.patch_variables(%{auth | incarnation_id: "previous"}, "key", values)

    assert {:error, :forbidden} =
             CallEngine.patch_variables(%{auth | call_id: "other"}, "key", values)

    assert {:ok, %{global_revision: 1, notification: :not_requested} = receipt} =
             CallEngine.patch_variables(auth, "key", values)

    assert {:ok, ^receipt} = CallEngine.patch_variables(auth, "key", values)

    assert %{"crm" => %{"name" => "Example"}} =
             CallVariables.briefing_values(CallVariables.whereis(auth.incarnation_id))

    assert :ok = CallEngine.hangup_call(auth.tenant_id, auth.room_id, auth.incarnation_id)
    assert {:error, :unavailable} = CallEngine.patch_variables(auth, "key", values)
  end
end
