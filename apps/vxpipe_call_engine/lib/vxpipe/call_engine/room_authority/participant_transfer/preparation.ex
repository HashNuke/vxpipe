defmodule Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.Preparation do
  @moduledoc false

  alias Vxpipe.CallEngine.PlanStartup.AgentDestination
  alias Vxpipe.CallEngine.RoomAuthority.ParticipantPreparation

  @derive {Inspect, only: [:destination, :participant]}
  @enforce_keys [:destination, :participant, :text_to_speech, :first_activation?]
  defstruct @enforce_keys ++ [speech_to_speech: nil]

  @type t :: %__MODULE__{
          destination: AgentDestination.t(),
          participant: ParticipantPreparation.t(),
          text_to_speech: nil | map(),
          speech_to_speech: nil | map(),
          first_activation?: boolean()
        }
end
