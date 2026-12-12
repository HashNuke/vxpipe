defmodule Vxpipe.CallEngine.SpeechOwnership do
  @moduledoc false

  import ExUnit.Assertions
  alias Vxpipe.CallEngine.{ParticipantCapabilitySupervisor, ParticipantSupervisor}

  def start_participant(room, participant_id, tenant \\ "test") do
    snapshot = %{tenant_id: tenant, room_id: room, participant_id: participant_id}
    generation = ParticipantSupervisor.new_generation()

    ExUnit.Callbacks.start_supervised!(
      {ParticipantSupervisor, snapshot: snapshot, generation: generation},
      id: {room, participant_id}
    )

    ParticipantSupervisor.ref(snapshot, generation)
  end

  def assert_sts(participant, capability) do
    assert_owned(participant, Vxpipe.CallEngine.Capability.SpeechToSpeech.Tree.parent(capability))
  end

  def assert_owned(participant, tree) do
    assert {_, supervisor, :supervisor, _} =
             List.keyfind(
               Supervisor.which_children(participant),
               ParticipantCapabilitySupervisor,
               0
             )

    assert List.keymember?(DynamicSupervisor.which_children(supervisor), tree, 1)
    supervisor
  end
end
