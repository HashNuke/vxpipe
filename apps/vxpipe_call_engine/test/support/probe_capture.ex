defmodule Vxpipe.CallEngine.TestProbeCapture do
  @moduledoc false
  import ExUnit.Callbacks
  import ExUnit.Assertions
  alias Vxpipe.CallEngine.CallVariablesFixture
  alias Vxpipe.CallEngine.Diagnostics.ProbeCapture
  alias Vxpipe.CallEngine.MediaPolicy.Authority

  def open(frame, agent, caller, epoch) do
    base = CallVariablesFixture.resolved_plan()

    participants =
      base.participants
      |> Map.update!(base.entry_caller, &%{&1 | participant_id: caller})
      |> Map.update!(base.entry_receiver, &%{&1 | participant_id: agent})

    plan = %{
      base
      | room_id: frame.room_id,
        tenant_id: frame.tenant_id,
        diagnostic: true,
        media_policy: %{base.media_policy | record_audio: true},
        participants: participants
    }

    authority =
      [plan: plan, incarnation_id: frame.incarnation_id]
      |> Authority.child_spec()
      |> Map.put(:significant, false)
      |> start_supervised!()

    assert {:ok, _} = Authority.admit(authority, caller)
    assert {:ok, _} = Authority.admit(authority, agent)

    assert {:ok, handle} =
             ProbeCapture.open(%{
               tenant_key: plan.tenant_id,
               call_id: plan.call_id,
               room_id: plan.room_id,
               incarnation_id: frame.incarnation_id,
               participant_id: caller,
               agent_id: agent,
               owner: self(),
               recording: true,
               ttl_ms: 60_000
             })

    assert :ok = ProbeCapture.bind(%{frame | participant_id: caller}, frame.connection_id, epoch)
    handle
  end

  def windows(handle, name) do
    assert {:ok, report} = ProbeCapture.evidence(handle, recording: true)
    Enum.find(report.stages, &(&1.stage == name)).windows
  end
end
