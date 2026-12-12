defmodule Vxpipe.CallEngine.RoomAuthority.ParticipantPreparation do
  @moduledoc false

  alias Vxpipe.CallEngine.Participant.Snapshot

  @derive {Inspect, only: [:snapshot]}
  @enforce_keys [:participant_supervisor, :snapshot, :activation_id]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          participant_supervisor: Vxpipe.CallEngine.ParticipantSupervisor.ref(),
          snapshot: Snapshot.t(),
          activation_id: nil | String.t()
        }
end
