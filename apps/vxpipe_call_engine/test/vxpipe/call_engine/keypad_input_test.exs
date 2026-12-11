defmodule Vxpipe.CallEngine.KeypadInputTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine
  alias Vxpipe.CallEngine.Command.CreateRoom

  test "routes supported keys to the exact room incarnation" do
    tenant = "tenant-keypad"
    room = "room-keypad-#{System.unique_integer([:positive])}"

    {:ok, create} =
      CreateRoom.new(
        tenant_id: tenant,
        room_id: room,
        actor_id: "actor",
        deadline: DateTime.add(DateTime.utc_now(), 5)
      )

    {:ok, snapshot} = CallEngine.create_room(create)
    incarnation = snapshot.incarnation_id
    event = %{source: :media_stream, event_id: "stream:2"}

    for key <- ~w(0 1 2 3 4 5 6 7 8 9 * #) do
      assert {:ok, {:ignored, :no_active_participant}} =
               CallEngine.keypad_input(tenant, room, incarnation, "caller", key, event)
    end

    assert {:error, :room_unavailable} =
             CallEngine.keypad_input(tenant, room, "stale", "caller", "1", event)

    assert :ok = CallEngine.end_call(tenant, room, incarnation)

    assert {:error, :room_unavailable} =
             CallEngine.keypad_input(tenant, room, incarnation, "caller", "1", event)
  end

  test "rejects malformed keys, sources and event ids before room lookup" do
    event = %{source: :media_stream, event_id: "provider-id"}

    for {key, metadata} <- [
          {"A", event},
          {"10", event},
          {"1", %{}},
          {"1", %{event | source: :webhook}},
          {"1", %{event | event_id: ""}},
          {"1", %{event | event_id: String.duplicate("x", 257)}}
        ] do
      assert {:error, :invalid_keypad_input} =
               CallEngine.keypad_input("tenant", "room", "incarnation", "caller", key, metadata)
    end
  end
end
