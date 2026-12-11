defmodule Vxpipe.CallEngine.RoomAuthority.EntryUsageAuthorizationTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.RoomAuthority.{State, UsageObservations, UsageSource}

  test "only the current opening voice, participant run and activation authorize Entry usage" do
    run = self()
    voice = start_supervised!({Agent, fn -> :voice end})
    participant = %{participant_id: "entry"}
    entry = %{binding: {participant, "activation", run}, playback: %{capability: %{pid: voice}}}
    state = struct(State, entry_run: entry)

    assert {:ok, %{participant_id: "entry", activation_id: "activation"}} =
             UsageSource.resolve_entry(state, run, "activation", voice)

    assert {:error, :unauthorized} = UsageSource.resolve_entry(state, voice, "activation", voice)
    assert {:error, :unauthorized} = UsageSource.resolve_entry(state, run, "obsolete", voice)
    assert {:error, :unauthorized} = UsageSource.resolve_entry(state, run, "activation", run)

    released = %{state | entry_run: nil}
    assert {:error, :unauthorized} = UsageSource.resolve_entry(released, run, "activation", voice)
    assert UsageObservations.record_entry(released, run, "activation", voice, [:late]) == released
    assert {:error, :unauthorized} = UsageSource.resolve(released, voice)
  end
end
